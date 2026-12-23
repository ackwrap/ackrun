import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_client_environment.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_client_integrator.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_local_model_services.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_local_report.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_local_sessions.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_subscription_scanner.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_tray.dart';
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_desktop/ui/window_title_bar.dart';
import 'package:ackwrap_desktop/ui/ai_workbench/ai_workbench_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

part 'ai_desktop_cases.dart';
part 'ai_network_exit_cases.dart';
part 'ai_panel_controls_cases.dart';
part 'ai_local_insights_cases.dart';
part 'ai_resource_library_cases.dart';

class _ProjectPlatform extends AiClientPlatform {
  _ProjectPlatform(this.integrator);
  final AiClientIntegrator integrator;
  int listed = 0;
  String? folder;
  bool reject = false;
  final requests = <AiProjectLaunch>[];
  @override
  bool get supportsWsl => true;
  @override
  Future<List<String>> distributions() async {
    listed++;
    return ['Ubuntu', 'Unavailable'];
  }

  @override
  Future<AiClientIntegrator> wslIntegrator(String name) async {
    if (name != 'Ubuntu') throw const FormatException();
    return integrator;
  }

  @override
  Future<void> openConfigDirectory(String configPath) async {
    folder = configPath;
  }

  @override
  Future<void> launch(AiProjectLaunch request) async {
    if (reject) throw const FileSystemException();
    requests.add(request);
  }
}

Future<({bool installed, String version})> _fixtureInstalled(
  AiCliClient _,
) async => (installed: true, version: 'fixture');

void main() {
  test('local report transfers complete UTF-8 history and rejects malformed data', () async {
    final data = utf8.encode(jsonEncode({
      'saved_at': 1234567890,
      'sessions': [
        for (var i = 0; i < 1200; i++) {'title': 'session-$i-\u2603'},
      ],
    }));
    final reader = AiLocalReport(null);
    final rows = await reader.parseReport(
      TransferableTypedData.fromList([data]),
      'untitled',
    );
    expect(rows, hasLength(1200));
    expect(rows.last.title, 'session-1199-\u2603');
    expect(rows.last.localReport, isTrue);
    expect(reader.savedAt, 1234567890);
    await expectLater(
      reader.parseReport(
        TransferableTypedData.fromList([Uint8List.fromList([0xff])]),
        'untitled',
      ),
      throwsFormatException,
    );
  });

  test('Local key imports keep provider endpoints isolated', () {
    final home = Directory.systemTemp.createTempSync('ack-import-scope-');
    addTearDown(() => home.deleteSync(recursive: true));
    void write(String path, String data) {
      final file = File('${home.path}/$path');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(data);
    }
    write('.codex/auth.json', '{"OPENAI_API_KEY":"fixture-key"}');
    write('.claude/settings.json', '{"env":{"ANTHROPIC_API_KEY":"fixture-key","ANTHROPIC_MODEL":"fixture-model"}}');
    write('.local/share/opencode/auth.json', '{"openai":{"type":"api","key":"fixture-key"}}');
    final accounts = scanLocalSubscriptions(homeDirectoryOverride: home);
    expect(accounts, hasLength(3));
    expect(accounts.every((a) => a.kind == 'api_key'), isTrue);
    expect(accounts[1].suggestedModels, ['fixture-model']);
    write('.codex/config.toml', 'model_provider = "custom"');
    write('.claude/settings.json', '{"env":{"ANTHROPIC_BASE_URL":"https://fixture.invalid","ANTHROPIC_API_KEY":"fixture-key"}}');
    write('.config/opencode/opencode.jsonc', '{"provider":{"openai":{"options":{"baseURL":"https://fixture.invalid"}}}}');
    expect(scanLocalSubscriptions(homeDirectoryOverride: home), isEmpty);
  });

  _desktopOperationsTests();
  _networkExitTests();
  _panelControlsTests();
  _localInsightsTests();
  _resourceLibraryTests();
  for (final width in [380.0, 1100.0]) {
    testWidgets('Hidden workbench coalesces live reads at $width', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final home = Directory.systemTemp.createTempSync();
      addTearDown(() => home.deleteSync(recursive: true));
      final events = StreamController<RealtimeEvent>.broadcast();
      addTearDown(events.close);
      final visible = ValueNotifier(true);
      addTearDown(visible.dispose);
      var status = 0, history = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AckwrapToastHost(
              child: AiWorkbenchPage(
                windowVisibility: visible,
                realtimeEvents: events.stream,
                clientIntegrator: AiClientIntegrator(
                  homeDirectoryOverride: home,
                ),
                call: (route, {body, query}) async {
                  if (route == ManagementRoute.getAiStatus) status++;
                  if (route == ManagementRoute.getAiHistory) {
                    history++;
                    return {'days': [], 'recent': []};
                  }
                  return _state({});
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      status = history = 0;
      events.add(const RealtimeEvent(type: 'ai.request'));
      await tester.pump();
      visible.value = false;
      for (var i = 0; i < 1000; i++) {
        events.add(const RealtimeEvent(type: 'ai.request'));
      }
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      expect((status, history), (0, 0));
      visible.value = true;
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect((status, history), (1, 1));
      await tester.pumpWidget(const SizedBox());
      expect(events.hasListener, isFalse);
      visible.value = false;
      visible.value = true;
      await tester.pump(const Duration(seconds: 2));
      expect((status, history), (1, 1));
    });

    testWidgets('Projects keep WSL independent and retry safely at $width', (
      tester,
    ) async {
      final initial = desktopLocale;
      initializeDesktopLanguage([Locale(width < 500 ? 'zh' : 'en')]);
      addTearDown(() => initializeDesktopLanguage([initial]));
      await tester.binding.setSurfaceSize(Size(width, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final root = Directory.systemTemp.createTempSync('ackwrap_ai_projects_');
      addTearDown(() => root.deleteSync(recursive: true));
      final native = AiClientIntegrator(
        binaryProbe: _fixtureInstalled,
        homeDirectoryOverride: Directory('${root.path}/native')..createSync(),
      );
      final wsl = AiClientIntegrator(
        homeDirectoryOverride: Directory('${root.path}/wsl')..createSync(),
        inspectBinary: (client) async => (
          installed: true,
          version: 'demo 1.0',
          path: '/usr/bin/${client.id}',
        ),
      );
      final platform = _ProjectPlatform(wsl);
      await wsl.applyTogether([
        await wsl.preview(
          const AiClientApplyRequest(
            client: AiCliClient.codex,
            mode: AiClientMode.gateway,
            model: 'demo',
            gatewayRunning: true,
            gatewayPort: 3426,
            gatewayProtocol: 'openai',
            gatewayAccessKey: 'fixture',
          ),
        ),
      ], gatewayInstance: 'demo');
      final config = File((await wsl.inspect(AiCliClient.codex)).configPath);
      final original = config.readAsStringSync();
      Map<String, dynamic>? project;
      var saves = 0, launches = 0;
      var instance = 'demo';
      var running = true;
      var allowResume = false;
      const firstKey = 'abcdefabcdefabcdefabcdefabcdefab';
      const uuid = '20262026-0000-4000-b000-000000000007';
      final reports = <Map>[];
      const stats = {
        'requests': 2,
        'input_tokens': 1000,
        'input_samples': 1,
        'cache_read_tokens': 250,
        'cache_read_samples': 1,
        'cache_hits': 250,
        'cache_base': 1000,
        'compactions': 1,
      };
      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        if (route == ManagementRoute.getAiHistory) {
          return {'days': [], 'recent': []};
        }
        if (route == ManagementRoute.postAiHistory && body is Map) {
          reports.add(body);
          if (body['view'] != 'sessions') return {'recent': []};
          final next = body['before_id'] == 42;
          return {
            'sessions': {
              'total': 2,
              'summary': stats,
              'snapshot_id': 48,
              'items': [
                {
                  ...stats,
                  'first': 2000,
                  'can_resume': !next,
                  'latest': {
                    'session_key': next ? 'other' : firstKey,
                    'client': 'codex',
                    'project_id': 'project',
                    'model': 'demo',
                    'provider': 'Fixture',
                    'time': 5000,
                    'status': 200,
                    'input_tokens': 750,
                    'cache_read_tokens': 250,
                    'context': {
                      'window': 4000,
                      'input_known': true,
                      'cache_read_known': true,
                      'parts': {'system': 400, 'prompt': 600},
                    },
                  },
                  'points': [
                    {'time': 2000},
                    {'time': 3000, 'input': 3000, 'compacted': true},
                    {'time': 5000, 'input': 1000, 'inferred': true},
                  ],
                },
              ],
            },
            if (!next) ...{'next_time': 5000, 'next_id': 42},
          };
        }
        if (route == ManagementRoute.postAiPreview &&
            body is Map &&
            body['action'] == 'project_launch_preview') {
          if (project?['source'] == '') return {'project': project};
          if (body.containsKey('resume_session')) {
            expect(body['resume_session'], firstKey);
          }
          return {
            'project': project,
            'instance': instance,
            'port': 3426,
            if (allowResume && body['resume_session'] == firstKey)
              'resume_id': uuid,
          };
        }
        if (route == ManagementRoute.postAiWorkspace && body is Map) {
          switch (body['action']) {
            case 'project_save':
              if (++saves == 1) {
                throw const ApiException(
                  'Duplicate',
                  code: 'AI_PROJECT_DUPLICATE',
                );
              }
              project = {
                ...Map<String, dynamic>.from(body['project'] as Map),
                'id': 'project',
                'revision': saves,
                'launch_model': (body['project'] as Map)['source'] == ''
                    ? ''
                    : 'ackwrap-project-test',
              };
            case 'project_launched':
              launches++;
              project = {...project!, 'last_launch': 1000};
            case 'project_remove':
              project = null;
          }
        }
        return {
          'available': true,
          'running': running,
          if (running) 'port': 3426,
          if (running) 'protocol': 'openai',
          if (running) 'source': 'p1',
          if (running) 'instance': instance,
          'requests': 0,
          'failed': 0,
          'metered': 0,
          'input_tokens': 0,
          'output_tokens': 0,
          'workspace': {
            'providers': [
              {
                'id': 'p1',
                'name': 'Fixture',
                'protocol': 'openai',
                'models': ['demo'],
                'enabled': true,
              },
            ],
            'routes': [],
            'settings': {
              'retention_days': 30,
              'projects': [?project],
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
                clientPlatform: platform,
                clientIntegrator: native,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Finder key(String id) => find.byKey(ValueKey(id));
      Future<void> tap(String id) async {
        final target = key(id);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap('ai-tab-clients');
      expect(platform.listed, 0);
      expect(find.text('/usr/bin/codex'), findsNothing);
      await tap('ai-env-refresh');
      await tap('ai-env-wsl:Unavailable');
      expect(find.text(strings.aiEnvironmentFailed), findsOneWidget);
      expect(find.text('/usr/bin/codex'), findsNothing);
      await tap('ai-env-wsl:Ubuntu');
      expect(find.text('/usr/bin/codex'), findsOneWidget);
      expect(find.text(strings.aiEnvironmentFailed), findsNothing);
      await tap('ai-cli-folder-codex');
      expect(platform.folder, config.path);
      await tap('ai-cli-guide-codex');
      expect(find.text(strings.aiCliGuideHint), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, strings.aiClose).last);
      await tester.pumpAndSettle();
      await tap('ai-project-add');
      await tester.enterText(key('ai-project-name'), 'Sample');
      await tester.enterText(key('ai-project-directory'), 'relative');
      await tap('ai-project-save');
      expect(find.text(strings.aiProjectInvalid), findsOneWidget);
      expect(saves, 0);
      await tester.enterText(key('ai-project-directory'), '/home/user/sample');
      await tap('ai-project-target');
      await tap('ai-picker-model-p1-demo');
      await tap('ai-project-save');
      expect(find.text(strings.aiProjectDuplicate), findsOneWidget);
      await tap('ai-project-save');
      expect(project?['source'], 'p1');
      expect(project?['model'], 'demo');
      expect(project?['environment'], 'wsl:Ubuntu');
      await tap('ai-project-edit-project');
      await tester.enterText(key('ai-project-name'), 'Cancelled change');
      await tester.tap(find.widgetWithText(TextButton, strings.cancel).last);
      await tester.pumpAndSettle();
      expect(project?['name'], 'Sample');
      expect(saves, 2);
      await tap('ai-project-favorite-project');
      expect(project?['favorite'], isTrue);
      await tap('ai-env-native');
      expect(key('ai-project-row-project'), findsNothing);
      await tap('ai-env-wsl:Ubuntu');
      config.writeAsStringSync('$original\n# edited\n');
      await tap('ai-project-launch-project');
      expect(find.text(strings.aiProjectConnect), findsOneWidget);
      expect(platform.requests, isEmpty);
      config.writeAsStringSync(original);
      instance = 'restarted';
      await tap('ai-project-favorite-project');
      await tap('ai-project-launch-project');
      expect(find.text(strings.aiProjectConnect), findsOneWidget);
      expect(platform.requests, isEmpty);
      instance = 'demo';
      await tap('ai-project-favorite-project');
      platform.reject = true;
      await tap('ai-project-launch-project');
      expect(find.text(strings.aiProjectLaunchFailed), findsOneWidget);
      expect(launches, 0);
      platform.reject = false;
      await tap('ai-project-launch-project');
      expect(find.text(strings.aiProjectSubmitted), findsOneWidget);
      expect(launches, 1);
      expect(platform.requests.single.directory, '/home/user/sample');
      expect(platform.requests.single.model, 'ackwrap-project-test');
      expect(platform.requests.single.executable, '/usr/bin/codex');
      await tap('ai-project-sessions-project');
      expect(reports.last['project_id'], 'project');
      expect(find.textContaining('25.0%'), findsWidgets);
      await tap('ai-session-next');
      expect(reports.last['before_time'], 5000);
      expect(reports.last['snapshot_id'], 48);
      await tap('ai-session-expand-other');
      expect(key('ai-session-resume-other'), findsNothing);
      await tap('ai-session-prev');
      expect(reports.last.containsKey('before_id'), isFalse);
      await tap('ai-session-expand-$firstKey');
      expect(find.text(strings.aiSessionParts), findsOneWidget);
      expect(find.textContaining('(25.0%)'), findsOneWidget);
      await tap('ai-session-resume-$firstKey');
      await tester.tap(find.widgetWithText(TextButton, strings.cancel).last);
      await tester.pumpAndSettle();
      expect(launches, 1);
      await tap('ai-session-resume-$firstKey');
      await tap('ai-session-confirm');
      expect(find.text(strings.aiSessionUnavailable), findsOneWidget);
      expect(platform.requests, hasLength(1));
      allowResume = true;
      await tap('ai-session-resume-$firstKey');
      await tap('ai-session-confirm');
      expect(launches, 2);
      expect(platform.requests.last.environment, 'wsl:Ubuntu');
      expect(platform.requests.last.arguments, [
        'resume',
        uuid,
        '--model',
        'ackwrap-project-test',
      ]);
      await tap('ai-session-events-$firstKey');
      expect(reports.last['dimension'], 'session');
      expect(reports.last['value'], firstKey);
      expect(reports.last['compactions_only'], isTrue);
      await tap('ai-tab-clients');
      expect(config.readAsStringSync(), original);
      await tap('ai-project-edit-project');
      await tap('ai-project-reset');
      await tap('ai-project-client-claude');
      running = false;
      await tap('ai-project-save');
      expect(project?['source'], '');
      expect(project?['client'], 'claude');
      await tap('ai-project-launch-project');
      expect(launches, 3);
      expect(platform.requests.last.client, AiCliClient.claudeCode);
      expect(platform.requests.last.arguments, isEmpty);
      expect(config.readAsStringSync(), original);
      await tap('ai-project-remove-project');
      await tester.tap(find.widgetWithText(TextButton, strings.cancel).last);
      await tester.pumpAndSettle();
      expect(key('ai-project-row-project'), findsOneWidget);
      await tap('ai-project-remove-project');
      await tap('ai-project-remove-confirm');
      expect(key('ai-project-row-project'), findsNothing);
      expect(config.existsSync(), isTrue);
      expect(tester.takeException(), isNull);
    });
    testWidgets(
      'Provider accounts preserve disabled state, retry authorization and check quotas at $width',
      (tester) async {
        final initial = desktopLocale;
        initializeDesktopLanguage([Locale(width < 500 ? 'zh' : 'en')]);
        addTearDown(() => initializeDesktopLanguage([initial]));
        await tester.binding.setSurfaceSize(Size(width, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final home = Directory.systemTemp.createTempSync('ackwrap_accounts_');
        addTearDown(() => home.deleteSync(recursive: true));
        var enabled = true, checks = 0, revision = 1, spareRevision = 1;
        final phases = <String>[];
        Future<Object?> call(
          ManagementRoute route, {
          Object? body,
          Map<String, String>? query,
        }) async {
          if (route == ManagementRoute.getAiHistory) {
            return {'recent': [], 'days': []};
          }
          if (route == ManagementRoute.postAiWorkspace) {
            final edit = body as Map;
            expect(edit['action'], 'account_save');
            expect(edit.containsKey('api_key'), isFalse);
            enabled = edit['account']['enabled'] as bool;
            revision++;
          }
          if (route == ManagementRoute.postAiAuthorize) {
            final input = body as Map;
            phases.add(input['action'] as String);
            if (input['action'] == 'begin') {
              expect(input['account_id'], 'a');
              expect(input['revision'], 2);
              return {
                'flow_id': 'test-flow',
                'url': 'https://openrouter.ai/auth?code_challenge=fixture',
              };
            }
            expect(input['flow_id'], 'test-flow');
            if (input['action'] == 'complete') {
              if (input['code'] == 'invalid') {
                throw const ApiException(
                  'fixture',
                  code: 'AI_AUTH_FAILED',
                  statusCode: 502,
                );
              }
              expect(input['code'], 'approved');
              revision++;
              return {'saved': true};
            }
            return {'cancelled': true};
          }
          if (route == ManagementRoute.getAiQuotas) {
            checks++;
            if (checks == 3) spareRevision++;
            return {
              'providers': [
                {
                  'provider_id': 'p',
                  'provider_name': 'Fixture',
                  'account_id': 'a',
                  'account_revision': revision,
                  'account_name': 'Primary',
                  'error': 'AI_ACCOUNT_DISABLED',
                },
                {
                  'provider_id': 'p',
                  'provider_name': 'Fixture',
                  'account_id': 'b',
                  'account_revision': spareRevision,
                  'account_name': 'Spare',
                  if (checks == 3) 'error': 'AI_ACCOUNT_CHANGED',
                  'supported': checks != 3,
                  'windows': checks == 1 || checks == 3
                      ? []
                      : [
                          {
                            'name': 'Daily',
                            'used_percent': 100,
                            'resets_at': DateTime.now()
                                .add(const Duration(minutes: 8))
                                .millisecondsSinceEpoch,
                          },
                          {
                            'name': 'Previous',
                            'used_percent': 100,
                            'resets_at':
                                DateTime.now()
                                    .subtract(const Duration(hours: 1))
                                    .millisecondsSinceEpoch ~/
                                1000,
                          },
                        ],
                },
              ],
            };
          }
          return {
            'available': true,
            'running': false,
            'workspace': {
              'providers': [
                {
                  'id': 'p',
                  'name': 'Fixture',
                  'enabled': true,
                  'protocol': 'openai',
                  'base_url': 'https://openrouter.ai/api/v1',
                  'models': ['model'],
                  'preferred_account': 'a',
                  'has_key': true,
                  'requires_account': true,
                  'accounts': [
                    {
                      'id': 'a',
                      'name': 'Primary',
                      'kind': 'openrouter_oauth',
                      'enabled': enabled,
                      'revision': revision,
                    },
                    {
                      'id': 'b',
                      'name': 'Spare',
                      'kind': 'api_key',
                      'enabled': true,
                      'revision': spareRevision,
                    },
                  ],
                },
              ],
              'routes': [],
            },
          };
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: ackwrapTheme(Brightness.dark),
            home: Scaffold(
              body: AiWorkbenchPage(
                call: call,
                clientIntegrator: AiClientIntegrator(
                  homeDirectoryOverride: home,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(Finder target) async {
          await tester.ensureVisible(target);
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        await tap(find.byKey(const ValueKey('ai-tab-providers')));
        await tap(find.textContaining(strings.aiAccountSelected));
        await tap(find.byKey(const ValueKey('ai-account-toggle-a')));
        expect(enabled, isFalse);
        expect(
          find.text('${strings.aiAccountSelected} · Spare'),
          findsOneWidget,
        );
        await tap(find.byKey(const ValueKey('ai-reauthorize-a')));
        await tap(find.text(strings.aiAuthBegin));
        expect(find.byKey(const ValueKey('ai-auth-code')), findsOneWidget);
        await tap(find.text(strings.cancel).last);
        expect(phases, ['begin', 'cancel']);
        await tap(find.byKey(const ValueKey('ai-reauthorize-a')));
        await tap(find.text(strings.aiAuthBegin));
        final field = find.byKey(const ValueKey('ai-auth-code'));
        await tester.enterText(field, 'invalid');
        await tap(find.text(strings.aiSave).last);
        expect(find.text(strings.aiAuthFailed), findsOneWidget);
        await tester.enterText(field, 'approved');
        await tap(find.text(strings.aiSave).last);
        expect(phases, ['begin', 'cancel', 'begin', 'complete', 'complete']);
        expect(revision, 3);
        expect(
          find.text('${strings.aiAccountSelected} · Spare'),
          findsOneWidget,
        );
        await tap(find.byKey(const ValueKey('ai-tab-usage')));
        expect(checks, 0);
        await tap(find.byKey(const ValueKey('ai-quotas-check')));
        expect(checks, 1);
        expect(find.text(strings.aiQuotaUnknown), findsOneWidget);
        expect(find.text(strings.aiDisabled), findsWidgets);
        await tap(find.byKey(const ValueKey('ai-quotas-check')));
        expect(find.text(strings.aiQuotaExhausted), findsOneWidget);
        expect(find.text(strings.aiResetSoon), findsOneWidget);
        expect(find.text(strings.aiResetPassed), findsOneWidget);
        await tap(find.byKey(const ValueKey('ai-tab-providers')));
        await tester.pump(const Duration(minutes: 1));
        expect(find.textContaining(strings.aiResetSoon), findsOneWidget);
        expect(checks, 2);
        await tap(find.byKey(const ValueKey('ai-tab-usage')));
        await tap(find.byKey(const ValueKey('ai-quotas-check')));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        expect(find.text(strings.aiAccountChanged), findsOneWidget);
        expect(find.text(strings.aiQuotaExhausted), findsNothing);
        expect(checks, 3);
        await tap(find.byKey(const ValueKey('ai-quotas-check')));
        expect(find.text(strings.aiAccountChanged), findsNothing);
        expect(find.text(strings.aiQuotaExhausted), findsOneWidget);
        expect(checks, 4);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final width in [380.0, 1120.0]) {
    testWidgets(
      'Local gateway validates, retries, starts and stops at $width',
      (tester) async {
        final initial = desktopLocale;
        initializeDesktopLanguage([Locale(width < 500 ? 'zh' : 'en')]);
        addTearDown(() => initializeDesktopLanguage([initial]));
        await tester.binding.setSurfaceSize(Size(width, 740));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        var catalogCalls = 0;
        var probeCalls = 0;
        var starts = 0;
        var running = false;
        Future<Object?> call(
          ManagementRoute route, {
          Object? body,
          Map<String, String>? query,
        }) async {
          if (route == ManagementRoute.postAiTestProvider) {
            probeCalls++;
            expect((body as Map)['id'], 'p1');
            if (probeCalls == 1) {
              return {
                'ok': false,
                'kind': 'directory',
                'code': 'AI_MODELS_AUTH',
                'latency_ms': 42,
              };
            }
            return {
              'ok': true,
              'kind': 'directory',
              'model_count': 3,
              'latency_ms': 18,
            };
          }
          if (route == ManagementRoute.getAiModels) {
            catalogCalls++;
            if (catalogCalls == 1) {
              throw const ApiException('Catalog unavailable');
            }
            return {
              'instance': 'test-instance',
              'ids': ['atlas-chat', 'nova-code'],
              'more': true,
            };
          }
          if (route == ManagementRoute.postAiStart) {
            starts++;
            expect((body as Map)['source'], 'p1');
            if (starts == 1) throw const ApiException('Port unavailable');
            running = true;
          }
          if (route == ManagementRoute.postAiStop) running = false;
          return {
            'available': true,
            'workspace': {
              'providers': [
                {
                  'id': 'p1',
                  'name': 'Fixture',
                  'protocol': 'anthropic',
                  'models': ['fixture'],
                  'enabled': true,
                },
              ],
              'routes': [],
            },
            if (running) 'source': 'p1',
            'running': running,
            'requests': 2,
            'instance': 'test-instance',
            'metered': 1,
            'input_tokens': 8,
            'output_tokens': 5,
            'failed': 1,
            'port': 3426,
            'protocol': 'anthropic',
            if (route == ManagementRoute.postAiStart)
              'access_key': 'synthetic-only',
          };
        }

        final home = Directory.systemTemp.createTempSync('ackwrap_ai_ui_');
        addTearDown(() => home.deleteSync(recursive: true));
        final integrator = AiClientIntegrator(
          homeDirectoryOverride: home,
          binaryProbe: _fixtureInstalled,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: ackwrapTheme(Brightness.dark),
            home: Scaffold(
              body: AiWorkbenchPage(call: call, clientIntegrator: integrator),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(String label) async {
          final target = find.text(label).last;
          await tester.ensureVisible(target);
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        await tap(strings.aiProviders);
        await tap(strings.aiTestProvider);
        expect(find.text(strings.aiDirectoryAuth), findsOneWidget);
        await tap(strings.aiTestProvider);
        expect(find.text(strings.aiTestDirectoryOk(3, 18)), findsOneWidget);
        await tap(strings.aiStart);
        await tap(strings.aiStart);
        expect(find.text('Port unavailable'), findsOneWidget);
        await tap(strings.aiStart);
        expect(find.textContaining('Fixture'), findsOneWidget);
        expect(find.text('synthetic-only'), findsNothing);
        await tap(strings.aiRefresh);
        expect(find.text(strings.aiAccess), findsOneWidget);
        expect(catalogCalls, 0);
        await tap(strings.aiLoadModels);
        expect(find.text('Catalog unavailable'), findsOneWidget);
        await tap(strings.aiLoadModels);
        expect(find.text(strings.aiModelsMore), findsOneWidget);
        final filter = find.byType(TextField);
        await tester.ensureVisible(filter);
        await tester.enterText(filter, 'NOVA');
        await tester.pumpAndSettle();
        expect(find.text('atlas-chat'), findsNothing);
        expect(find.text('nova-code'), findsOneWidget);
        expect(catalogCalls, 2);
        await tap(strings.aiStop);
        await tap(strings.aiCancel);
        expect(running, isTrue);
        await tap(strings.aiStop);
        await tap(strings.aiStop);
        await tap(strings.aiOverview);
        expect(find.text(strings.aiStopped), findsOneWidget);
        expect(find.text(strings.aiAccess), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets('An older backend does not expose gateway controls', (
    tester,
  ) async {
    final home = Directory.systemTemp.createTempSync('ackwrap_ai_old_');
    addTearDown(() => home.deleteSync(recursive: true));
    await tester.pumpWidget(
      MaterialApp(
        theme: ackwrapTheme(Brightness.light),
        home: Scaffold(
          body: AiWorkbenchPage(
            call: (route, {body, query}) async => {'available': false},
            clientIntegrator: AiClientIntegrator(
              homeDirectoryOverride: home,
              binaryProbe: _fixtureInstalled,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(strings.aiUnavailable), findsOneWidget);
    expect(find.text(strings.aiStart), findsNothing);
  });

  for (final width in [400.0, 1120.0]) {
    testWidgets(
      'CLI integration previews, applies, warns before stop and restores at $width',
      (tester) async {
        final initial = desktopLocale;
        initializeDesktopLanguage([Locale(width < 500 ? 'zh' : 'en')]);
        addTearDown(() => initializeDesktopLanguage([initial]));
        await tester.binding.setSurfaceSize(Size(width, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final home = Directory.systemTemp.createTempSync('ackwrap_ai_cli_ui_');
        addTearDown(() => home.deleteSync(recursive: true));
        final sep = Platform.pathSeparator;
        File('${home.path}$sep.claude.json').writeAsStringSync(
          '{"oauthAccount":{"emailAddress":"fixture@example.invalid"}}',
        );
        final integrator = AiClientIntegrator(
          homeDirectoryOverride: home,
          binaryProbe: _fixtureInstalled,
        );

        var running = false;
        Future<Object?> call(
          ManagementRoute route, {
          Object? body,
          Map<String, String>? query,
        }) async {
          if (route == ManagementRoute.postAiStart) running = true;
          if (route == ManagementRoute.postAiStop) running = false;
          return {
            'available': true,
            'workspace': {
              'providers': [
                {
                  'id': 'p1',
                  'name': 'Fixture Anthropic',
                  'protocol': 'anthropic',
                  'models': ['claude-sonnet-4-5'],
                  'enabled': true,
                },
              ],
              'routes': [],
            },
            if (running) 'source': 'p1',
            'running': running,
            'requests': 0,
            'instance': 'cli-ui-instance',
            'metered': 0,
            'input_tokens': 0,
            'output_tokens': 0,
            'failed': 0,
            'port': 3426,
            'protocol': 'anthropic',
            if (route == ManagementRoute.postAiStart)
              'access_key': 'synthetic-gw-secret-key',
          };
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: ackwrapTheme(Brightness.dark),
            home: Scaffold(
              body: AckwrapToastHost(
                child: AiWorkbenchPage(
                  call: call,
                  clientIntegrator: integrator,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        Future<void> tapText(String label) async {
          final target = find.text(label).last;
          await tester.ensureVisible(target);
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        Future<void> tapKey(String key) async {
          final target = find.byKey(ValueKey(key));
          await tester.ensureVisible(target);
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        // Start Anthropic gateway (lands on Clients tab).
        await tapText(strings.aiProviders);
        await tapText(strings.aiStart);
        await tapText(strings.aiStart);

        expect(find.text(strings.aiCliSectionTitle), findsOneWidget);
        expect(find.text(strings.aiCliOAuthDetected), findsOneWidget);

        // Configure Claude Code via gateway: preview first, ensure key is masked, then confirm apply.
        await tapKey('ai-cli-config-claude');
        await tapKey('ai-cli-preview-btn');
        expect(find.textContaining('synthetic-gw-secret-key'), findsNothing);
        expect(find.text(strings.aiCliConflictOAuth), findsOneWidget);
        await tapKey('ai-cli-apply-btn');

        expect(find.text(strings.aiCliStatusGateway), findsOneWidget);
        expect(
          find.byKey(const ValueKey('ai-cli-restore-claude')),
          findsOneWidget,
        );

        // Stopping gateway warns about dependent Claude Code client.
        await tapText(strings.aiStop);
        expect(
          find.text(strings.aiCliStopDependentWarning('Claude Code')),
          findsOneWidget,
        );
        await tapText(strings.aiCancel);
        expect(running, isTrue);

        // Restore backup removes dependency and clears backup button.
        await tapKey('ai-cli-restore-claude');
        expect(
          find.byKey(const ValueKey('ai-cli-restore-claude')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Phase 1 fixes: preview invalidation, 90d query, Gemini tag, quotas, client search',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1120, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final home = Directory.systemTemp.createTempSync('ackwrap_ai_p1_');
      addTearDown(() => home.deleteSync(recursive: true));
      final integrator = AiClientIntegrator(
        homeDirectoryOverride: home,
        binaryProbe: _fixtureInstalled,
      );

      final historyQueries = <Map<String, String>?>[];
      final now = DateTime.now();
      final today = now.toIso8601String().substring(0, 10);
      final resetFuture = now.millisecondsSinceEpoch ~/ 1000 + 7200;

      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        if (route == ManagementRoute.getAiHistory ||
            route == ManagementRoute.postAiHistory) {
          historyQueries.add(query);
          return {
            'days': [
              {
                'day': today,
                'count': 2,
                'failed': 0,
                'input_tokens': 100,
                'output_tokens': 50,
                'cost': 0.02,
                'priced': 2,
                'metered': 2,
                'first_byte_sum_ms': 400,
                'first_byte_count': 2,
                'speed_sum': 80.0,
                'speed_count': 2,
              },
            ],
            'recent': [
              {
                'time': now.millisecondsSinceEpoch,
                'client': 'Codex',
                'protocol': 'openai',
                'provider': 'OpenAI',
                'route': '',
                'requested_model': 'alias-fast',
                'model': 'gpt-5',
                'path': '/v1/responses',
                'status': 200,
                'duration_ms': 500,
                'first_byte_ms': 200,
                'tokens_per_sec': 40.0,
                'input_tokens': 100,
                'output_tokens': 50,
                'metered': true,
                'cost': 0.02,
                'priced': true,
                'attempts': 1,
              },
            ],
          };
        }
        if (route == ManagementRoute.getAiQuotas) {
          return {
            'providers': [
              {
                'provider_id': 'p1',
                'provider_name': 'Kimi Code',
                'supported': true,
                'plan': 'Pro',
                'windows': [
                  {
                    'name': '5h window',
                    'used_percent': 25.0,
                    'amount': 50,
                    'limit': 200,
                    'unit': 'req',
                    'resets_at': resetFuture,
                  },
                ],
              },
            ],
          };
        }
        return {
          'available': true,
          'workspace': {
            'providers': [
              {
                'id': 'p1',
                'name': 'OpenAI',
                'protocol': 'openai',
                'models': ['gpt-5'],
                'enabled': true,
              },
            ],
            'routes': [],
          },
          'source': 'p1',
          'running': true,
          'requests': 2,
          'instance': 'p1-instance',
          'metered': 2,
          'input_tokens': 100,
          'output_tokens': 50,
          'failed': 0,
          'port': 3426,
          'protocol': 'openai',
        };
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AckwrapToastHost(
              child: AiWorkbenchPage(call: call, clientIntegrator: integrator),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. 90-day history query param is passed
      expect(historyQueries, isNotEmpty);
      expect(historyQueries.first?['days'], '90');

      // 2. Clients tab shows Gemini protocol tag and invalidates preview on edit
      await tester.tap(find.byKey(const ValueKey('ai-tab-clients')));
      await tester.pumpAndSettle();
      expect(find.text(strings.aiGemini), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-cli-config-codex')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-cli-config-codex')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-cli-mode-direct')));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'https://api.openai.com/v1');
      await tester.enterText(fields.at(1), 'sk-test-synthetic-123');
      await tester.enterText(fields.at(2), 'gpt-5');
      await tester.tap(find.byKey(const ValueKey('ai-cli-preview-btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-cli-apply-btn')), findsOneWidget);
      // Editing model must invalidate preview and hide apply button
      await tester.enterText(fields.at(2), 'gpt-5-mini');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-cli-apply-btn')), findsNothing);
      await tester.tap(find.text(strings.aiCancel));
      await tester.pumpAndSettle();

      // 3. Usage tab shows period-consistent avg speed/TTFT & detailed quota
      await tester.ensureVisible(find.byKey(const ValueKey('ai-tab-usage')));
      await tester.tap(find.byKey(const ValueKey('ai-tab-usage')));
      await tester.pumpAndSettle();
      expect(find.text('200 ms'), findsWidgets);
      expect(find.text('40.0 tok/s'), findsWidgets);
      await tester.ensureVisible(find.byKey(const ValueKey('ai-quotas-check')));
      await tester.tap(find.byKey(const ValueKey('ai-quotas-check')));
      await tester.pumpAndSettle();
      expect(find.textContaining('50 / 200 req'), findsOneWidget);
      expect(find.textContaining('↻'), findsOneWidget);

      // 4. History tab searches by client name
      await tester.ensureVisible(find.byKey(const ValueKey('ai-tab-history')));
      await tester.tap(find.byKey(const ValueKey('ai-tab-history')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('ai-history-search')),
        'codex',
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.text('alias-fast → gpt-5'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Phase 2: provider presets, global model picker and inline quick CLI config',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final home = Directory.systemTemp.createTempSync('ackwrap_ai_p2_');
      addTearDown(() => home.deleteSync(recursive: true));
      final integrator = AiClientIntegrator(
        homeDirectoryOverride: home,
        binaryProbe: (c) async => (
          installed: c == AiCliClient.codex,
          version: c == AiCliClient.codex ? 'codex 0.42.0' : '',
        ),
      );

      final savedPayloads = <Map<String, dynamic>>[];
      var running = false;

      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        if (route == ManagementRoute.postAiWorkspace && body is Map) {
          savedPayloads.add(Map<String, dynamic>.from(body));
        }
        if (route == ManagementRoute.postAiStart) running = true;
        if (route == ManagementRoute.getAiHistory) {
          return {'days': [], 'recent': []};
        }
        return {
          'available': true,
          'workspace': {
            'providers': [
              {
                'id': 'p1',
                'name': 'OpenAI',
                'protocol': 'openai',
                'base_url': 'https://api.openai.com/v1',
                'models': ['gpt-5', 'gpt-5-mini'],
                'model_catalog': [
                  {
                    'id': 'gpt-5',
                    'context_window': 400000,
                    'supports_tools': true,
                    'supports_vision': true,
                    'supports_reasoning': true,
                    'input_price': 1.25,
                    'output_price': 10.0,
                  },
                ],
                'enabled': true,
              },
            ],
            'routes': [
              {
                'id': 'r1',
                'name': 'Coding Group',
                'strategy': 'latency',
                'members': [
                  {'provider': 'p1', 'model': 'gpt-5', 'weight': 1},
                ],
              },
            ],
          },
          if (running) 'source': 'p1',
          'running': running,
          'requests': 0,
          'instance': 'p2-instance',
          'metered': 0,
          'input_tokens': 0,
          'output_tokens': 0,
          'failed': 0,
          'port': 3426,
          'protocol': 'openai',
          if (route == ManagementRoute.postAiStart)
            'access_key': 'p2-gw-secret-key',
        };
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AckwrapToastHost(
              child: AiWorkbenchPage(call: call, clientIntegrator: integrator),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Provider preset auto-fills DeepSeek URL, models and catalog
      await tester.tap(find.byKey(const ValueKey('ai-tab-providers')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.aiProviderAdd));
      await tester.pumpAndSettle();
      final address = find.byKey(const ValueKey('ai-url'));
      final exit = find.byKey(const ValueKey('ai-editor-exit'));
      for (final url in [
        'http://localhost/v1',
        'http://[::1]/v1',
        'http://127.0.0.1/v1',
      ]) {
        await tester.enterText(address, url);
        await tester.pumpAndSettle();
        expect(exit, findsNothing);
        expect(find.byKey(const ValueKey('ai-editor-local')), findsOneWidget);
      }
      await tester.enterText(address, 'https://fixture.invalid/v1');
      await tester.pumpAndSettle();
      expect(exit, findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ai-preset-cat-domestic')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-preset-deepseek')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.aiSave));
      await tester.pumpAndSettle();
      expect(savedPayloads, isNotEmpty);
      final savedProvider = savedPayloads.last['provider'] as Map;
      expect(savedProvider['base_url'], 'https://api.deepseek.com/v1');
      expect((savedProvider['models'] as List), contains('deepseek-reasoner'));
      expect((savedProvider['model_catalog'] as List), isNotEmpty);

      // 2. Start gateway (lands on Clients tab) and verify inline quick model picker
      await tester.tap(find.text(strings.aiStart).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.aiStart).last);
      await tester.pumpAndSettle();

      expect(find.textContaining('codex 0.42.0'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-cli-quick-model-codex')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-cli-quick-model-codex')));
      await tester.pumpAndSettle();
      // Model picker shows route group + reasoning filter + model metadata
      expect(find.byKey(const ValueKey('ai-picker-route-r1')), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('ai-picker-filter-reasoning')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-picker-model-p1-gpt-5')));
      await tester.pumpAndSettle();
      // Redacted preview dialog opens automatically; confirm apply
      await tester.tap(find.byKey(const ValueKey('ai-cli-quick-apply-btn')));
      await tester.pumpAndSettle();

      final binding = savedPayloads.lastWhere(
        (p) => p['action'] == 'client_binding',
      );
      expect(binding['client_binding'], containsPair('source', 'p1'));
      expect(binding['client_binding'], containsPair('model', 'gpt-5'));
      expect(binding['instance'], 'p2-instance');
      expect(find.text(strings.aiCliRestartHint), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Phase 3: client bindings, config profiles and named gateway keys',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final home = Directory.systemTemp.createTempSync('ackwrap_ai_p3_');
      addTearDown(() => home.deleteSync(recursive: true));
      final integrator = AiClientIntegrator(
        homeDirectoryOverride: home,
        binaryProbe: _fixtureInstalled,
      );

      final bindings = <Map<String, dynamic>>[];
      final profiles = <Map<String, dynamic>>[];
      final keys = <Map<String, dynamic>>[];

      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        String? createdKey;
        if (route == ManagementRoute.postAiWorkspace && body is Map) {
          switch (body['action']) {
            case 'client_binding':
              final b = Map<String, dynamic>.from(
                body['client_binding'] as Map,
              );
              bindings.removeWhere((e) => e['client'] == b['client']);
              bindings.add(b);
            case 'profile_save':
              final p = Map<String, dynamic>.from(body['profile'] as Map);
              p['id'] = 'prof-1';
              profiles.add(p);
            case 'profile_apply':
              break;
            case 'gateway_key_create':
              final k = Map<String, dynamic>.from(body['gateway_key'] as Map);
              k['id'] = 'key-1';
              k['prefix'] = 'ak_gw_test12…';
              k['enabled'] = true;
              keys.add(k);
              createdKey = 'ak_gw_test1234567890synthetic';
          }
        }
        if (route == ManagementRoute.getAiHistory) {
          return {'days': [], 'recent': []};
        }
        return {
          'available': true,
          'workspace': {
            'providers': [
              {
                'id': 'p1',
                'name': 'OpenAI',
                'protocol': 'openai',
                'base_url': 'https://api.openai.com/v1',
                'models': ['gpt-5'],
                'enabled': true,
              },
            ],
            'routes': [],
            'settings': {
              'retention_days': 30,
              'client_bindings': bindings,
              'profiles': profiles,
              'gateway_keys': keys,
            },
          },
          'source': 'p1',
          'running': true,
          'requests': 0,
          'instance': 'p3-instance',
          'metered': 0,
          'input_tokens': 0,
          'output_tokens': 0,
          'failed': 0,
          'port': 3426,
          'protocol': 'openai',
          'created_key': ?createdKey,
        };
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AckwrapToastHost(
              child: AiWorkbenchPage(call: call, clientIntegrator: integrator),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Clients tab: set independent binding for Codex & save profile
      await tester.tap(find.byKey(const ValueKey('ai-tab-clients')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-cli-bind-codex')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-cli-bind-codex')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-picker-model-p1-gpt-5')));
      await tester.pumpAndSettle();
      expect(bindings.length, 1);
      expect(bindings.first['client'], 'codex');

      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-profile-save-btn')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-profile-save-btn')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('ai-profile-name-input')),
        'Dev Mode',
      );
      await tester.tap(find.byKey(const ValueKey('ai-profile-save-submit')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('ai-profile-card-prof-1')),
        findsOneWidget,
      );

      // 2. Gateway settings tab: create named key and display one-time secret
      await tester.ensureVisible(find.byKey(const ValueKey('ai-tab-settings')));
      await tester.tap(find.byKey(const ValueKey('ai-tab-settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-gateway-key-create')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('ai-key-name-input')),
        'CI Key',
      );
      await tester.tap(find.byKey(const ValueKey('ai-key-create-submit')));
      await tester.pumpAndSettle();
      expect(find.text('ak_gw_test1234567890synthetic'), findsOneWidget);
      await tester.tap(find.text(strings.aiClose));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('ai-gateway-key-key-1')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Phase 4: live routing topology, cooldown countdown, pause toggle and decision trace',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final home = Directory.systemTemp.createTempSync('ackwrap_ai_p4_');
      addTearDown(() => home.deleteSync(recursive: true));
      final integrator = AiClientIntegrator(
        homeDirectoryOverride: home,
        binaryProbe: _fixtureInstalled,
      );

      var pausedA = false;
      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        if (route == ManagementRoute.postAiWorkspace &&
            body is Map &&
            body['action'] == 'route_seat_pause') {
          pausedA = body['paused'] == true;
        }
        if (route == ManagementRoute.getAiHistory) {
          return {'days': [], 'recent': []};
        }
        return {
          'available': true,
          'workspace': {
            'providers': [
              {
                'id': 'pa',
                'name': 'Kimi',
                'protocol': 'anthropic',
                'models': ['kimi-for-coding'],
                'enabled': true,
              },
              {
                'id': 'pb',
                'name': 'DeepSeek',
                'protocol': 'openai',
                'models': ['deepseek-chat'],
                'enabled': true,
              },
            ],
            'routes': [
              {
                'id': 'r1',
                'name': 'Coding Group',
                'strategy': 'latency',
                'members': [
                  {'provider': 'pa', 'model': 'kimi-for-coding', 'weight': 1},
                  {'provider': 'pb', 'model': 'deepseek-chat', 'weight': 1},
                ],
              },
            ],
          },
          'source': 'r1',
          'running': true,
          'requests': 4,
          'instance': 'p4-instance',
          'metered': 4,
          'input_tokens': 200,
          'output_tokens': 100,
          'failed': 1,
          'port': 3426,
          'protocol': 'anthropic',
          'telemetry': {
            'strategy': 'latency',
            'route_name': 'Coding Group',
            'in_flight': [
              {
                'id': 'req-1',
                'client': 'codex',
                'route': 'Coding Group',
                'provider_id': 'pb',
                'provider_name': 'DeepSeek',
                'model': 'deepseek-chat',
                'started_at': DateTime.now().millisecondsSinceEpoch,
                'elapsed_ms': 320,
                'attempt': 1,
              },
            ],
            'members': [
              {
                'seat_key': 'pa|kimi-for-coding',
                'provider_id': 'pa',
                'provider_name': 'Kimi',
                'model': 'kimi-for-coding',
                'state': pausedA ? 'paused' : 'cooldown',
                'cooldown_sec': pausedA ? 0 : 35,
                'paused': pausedA,
                'hits': 1,
                'failed': 1,
              },
              {
                'seat_key': 'pb|deepseek-chat',
                'provider_id': 'pb',
                'provider_name': 'DeepSeek',
                'model': 'deepseek-chat',
                'state': 'responding',
                'in_flight': 1,
                'hits': 3,
                'failed': 0,
                'avg_latency_ms': 410,
                'avg_first_byte_ms': 140,
              },
            ],
            'decisions': [
              {
                'time': DateTime.now().millisecondsSinceEpoch,
                'client': 'codex',
                'route': 'Coding Group',
                'strategy': 'latency',
                'selected_provider': 'DeepSeek',
                'selected_model': 'deepseek-chat',
                'attempts': 2,
                'status': 200,
                'duration_ms': 410,
                'failover_reason': 'rate_limited',
                'steps': [
                  'strategy=latency',
                  'attempt 1: Kimi/kimi-for-coding -> 429 (cooldown 35s)',
                  'attempt 2: DeepSeek/deepseek-chat -> 200',
                ],
              },
            ],
          },
        };
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AckwrapToastHost(
              child: AiWorkbenchPage(call: call, clientIntegrator: integrator),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Overview shows live request card
      expect(find.textContaining('DeepSeek / deepseek-chat'), findsOneWidget);

      // Routes tab shows topology, cooldown 35s, responding state, decision steps & pause button
      await tester.tap(find.byKey(const ValueKey('ai-tab-routes')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('ai-route-topology-section')),
        findsOneWidget,
      );
      expect(find.text(strings.aiRouteStateCooldown(35)), findsOneWidget);
      expect(find.text(strings.aiRouteStateResponding), findsOneWidget);
      expect(
        find.textContaining('attempt 1: Kimi/kimi-for-coding -> 429'),
        findsOneWidget,
      );

      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-seat-toggle-pa|kimi-for-coding')),
      );
      await tester.tap(
        find.byKey(const ValueKey('ai-seat-toggle-pa|kimi-for-coding')),
      );
      await tester.pumpAndSettle();
      expect(pausedA, isTrue);
      expect(find.text(strings.aiRouteStatePaused), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Phase 5: multi-dimensional usage drill-down, cache metrics and request detail trace',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final home = Directory.systemTemp.createTempSync('ackwrap_ai_p5_');
      addTearDown(() => home.deleteSync(recursive: true));
      final integrator = AiClientIntegrator(
        homeDirectoryOverride: home,
        binaryProbe: _fixtureInstalled,
      );

      final now = DateTime.now();
      final today = now.toIso8601String().substring(0, 10);
      final reqTime = now.millisecondsSinceEpoch;
      Map? historyFilter;

      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        if (route == ManagementRoute.postAiHistory) historyFilter = body as Map;
        if (route == ManagementRoute.getAiHistory ||
            route == ManagementRoute.postAiHistory) {
          return {
            'days': [
              {
                'day': today,
                'count': 5,
                'failed': 1,
                'input_tokens': 1000,
                'output_tokens': 400,
                'cache_read_tokens': 1000,
                'cache_write_tokens': 200,
                'cost': 1.5,
                'priced': 5,
                'metered': 5,
              },
            ],
            'by_account': [
              {
                'key': 'acct-fixture',
                'label': 'Anthropic · Fixture team',
                'count': 5,
                'priced': 5,
                'metered': 5,
                'failed': 1,
                'cost': 1.5,
              },
            ],
            'by_model': [
              {
                'key': 'claude-sonnet-4-5',
                'count': 5,
                'failed': 1,
                'failovers': 1,
                'input_tokens': 1000,
                'output_tokens': 400,
                'cost': 1.5,
                'avg_duration_ms': 620,
                'avg_speed': 42.5,
              },
            ],
            'by_client': [
              {'key': 'claude-code', 'count': 5, 'failed': 1, 'cost': 1.5},
            ],
            'recent': [
              {
                'time': reqTime,
                'account_id': 'acct-fixture',
                'account_name': 'Fixture team',
                'billing': {
                  'reported_input': 1000,
                  'included_cache': 0,
                  'rates': {
                    'input': 1.0,
                    'output': 2.0,
                    'cache_read': 0.0,
                    'cache_write': 1.5,
                  },
                },
                'client': 'claude-code',
                'key_name': 'DevKey',
                'protocol': 'anthropic',
                'provider': 'Anthropic',
                'route': 'Coding Group',
                'requested_model': 'sonnet',
                'model': 'claude-sonnet-4-5',
                'path': '/v1/messages',
                'status': 200,
                'duration_ms': 620,
                'first_byte_ms': 180,
                'tokens_per_sec': 42.5,
                'session_key': '0123456789abcdef',
                'context': {
                  'input_known': true,
                  'output_known': true,
                  'cache_read_known': true,
                  'window': 8000,
                  'parts': {'system': 200, 'history': 1800},
                },
                'input_tokens': 1000,
                'output_tokens': 400,
                'cache_read_tokens': 1000,
                'metered': true,
                'cost': 1.5,
                'priced': true,
                'attempts': 2,
                'failover_reason': 'rate_limited',
                'network': {
                  'mode': 'mixed',
                  'actual': 'node',
                  'node': 'Example Node',
                  'actual_group': 'proxy',
                  'connect_ms': 18,
                },
                'decision_steps': [
                  'strategy=latency',
                  'attempt 1: Backup -> 429',
                  'attempt 2: Anthropic/claude-sonnet-4-5 -> 200',
                ],
              },
            ],
          };
        }
        return {
          'available': true,
          'workspace': {
            'providers': [],
            'routes': [],
            'settings': {
              'retention_days': 30,
              'daily_budget_usd': 5.0,
              'monthly_budget_usd': 100.0,
            },
          },
          'running': false,
          'requests': 5,
          'metered': 5,
          'input_tokens': 1000,
          'output_tokens': 400,
          'failed': 1,
        };
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AckwrapToastHost(
              child: AiWorkbenchPage(call: call, clientIntegrator: integrator),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Usage tab
      await tester.tap(find.byKey(const ValueKey('ai-tab-usage')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('ai-budget-cache-card')),
        findsOneWidget,
      );
      expect(
        find.text('45.5%'),
        findsOneWidget,
      ); // Reads / (uncached + reads + writes)

      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-usage-dim-account')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-usage-dim-account')));
      await tester.pumpAndSettle();
      expect(find.text('Anthropic · Fixture team'), findsOneWidget);
      final accountRow = find.byKey(
        const ValueKey('ai-breakdown-row-account-acct-fixture'),
      );
      await tester.ensureVisible(accountRow);
      await tester.tap(accountRow);
      await tester.pumpAndSettle();
      expect(historyFilter?['dimension'], 'account');
      expect(historyFilter?['value'], 'acct-fixture');
      await tester.ensureVisible(find.byKey(const ValueKey('ai-tab-usage')));
      await tester.tap(find.byKey(const ValueKey('ai-tab-usage')));
      await tester.pumpAndSettle();

      // Switch dimension to Client, then back to Model and drill down
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-usage-dim-client')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-usage-dim-client')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('ai-breakdown-row-client-claude-code')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('ai-usage-dim-model')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('ai-breakdown-row-model-claude-sonnet-4-5')),
      );
      await tester.pumpAndSettle();

      // Exact drill-down is independent of the free-text field.
      expect(find.byKey(const ValueKey('ai-history-filter')), findsOneWidget);
      expect(historyFilter?['dimension'], 'model');
      expect(historyFilter?['value'], 'claude-sonnet-4-5');
      expect(historyFilter?['query'], isEmpty);

      // Tap request row to open detail dialog with full decision steps
      await tester.tap(
        find.byKey(ValueKey('ai-request-row-$reqTime-claude-sonnet-4-5')),
      );
      await tester.pumpAndSettle();
      expect(find.text(strings.aiRequestDetailTitle), findsOneWidget);
      expect(find.text('proxy → Example Node'), findsOneWidget);
      expect(find.text('18 ms'), findsOneWidget);
      expect(find.text(strings.aiSessionParts), findsOneWidget);
      expect(find.text('0123456789'), findsOneWidget);
      expect(
        find.textContaining('W ${strings.aiSessionUnknown}'),
        findsWidgets,
      );
      expect(find.textContaining('(25.0%)'), findsOneWidget);
      expect(
        find.textContaining('attempt 2: Anthropic/claude-sonnet-4-5 -> 200'),
        findsOneWidget,
      );
      expect(find.text('DevKey'), findsWidgets);
      expect(find.text(strings.aiRateSnapshot), findsOneWidget);
      expect(find.text('Fixture team'), findsWidgets);
      await tester.tap(find.text(strings.aiClose));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Phase 6: conditional routing rule editor and privacy protection preview',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final home = Directory.systemTemp.createTempSync('ackwrap_ai_p6_');
      addTearDown(() => home.deleteSync(recursive: true));
      final integrator = AiClientIntegrator(
        homeDirectoryOverride: home,
        binaryProbe: _fixtureInstalled,
      );

      final condRules = <Map<String, dynamic>>[];
      Map<String, dynamic> privacy = {
        'enabled': false,
        'action': 'redact',
        'builtin_api_keys': true,
      };

      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        if (route == ManagementRoute.postAiPreview && body is Map) {
          expect(body['action'], 'privacy_preview');
          expect(body['privacy']['enabled'], isTrue);
          expect(body['sample'], startsWith('token '));
          return {
            'blocked': false,
            'hits': ['api_key'],
            'value': 'token [REDACTED:api_key]',
          };
        }
        if (route == ManagementRoute.postAiWorkspace && body is Map) {
          if (body['action'] == 'condition_rule_save') {
            final cr = Map<String, dynamic>.from(body['condition_rule'] as Map);
            cr['id'] = 'cond-1';
            condRules.add(cr);
          } else if (body['action'] == 'privacy_settings') {
            privacy = Map<String, dynamic>.from(body['privacy'] as Map);
          }
        }
        if (route == ManagementRoute.getAiHistory) {
          return {'days': [], 'recent': []};
        }
        return {
          'available': true,
          'workspace': {
            'providers': [
              {
                'id': 'p1',
                'name': 'VisionProvider',
                'protocol': 'openai',
                'models': ['gpt-5'],
                'enabled': true,
              },
            ],
            'routes': [],
            'settings': {
              'retention_days': 30,
              'condition_rules': condRules,
              'privacy': privacy,
            },
          },
          'source': 'p1',
          'running': true,
          'requests': 0,
          'instance': 'p6-instance',
          'metered': 0,
          'input_tokens': 0,
          'output_tokens': 0,
          'failed': 0,
          'port': 3426,
          'protocol': 'openai',
          'telemetry': {
            'strategy': 'priority',
            'in_flight': [],
            'members': [],
            'decisions': [],
            'privacy': {'scanned': 10, 'redacted': 2, 'blocked': 1},
          },
        };
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AckwrapToastHost(
              child: AiWorkbenchPage(call: call, clientIntegrator: integrator),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Add conditional routing rule in Routes tab
      await tester.tap(find.byKey(const ValueKey('ai-tab-routes')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-cond-rule-add')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-cond-rule-add')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('ai-cond-name-input')),
        'Vision images',
      );
      await tester.tap(find.byKey(const ValueKey('ai-cond-image-check')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-cond-target-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-picker-model-p1-gpt-5')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-cond-save-submit')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-cond-rule-cond-1')), findsOneWidget);

      // 2. Explicit local preview must not save the configuration.
      await tester.ensureVisible(find.byKey(const ValueKey('ai-tab-settings')));
      await tester.tap(find.byKey(const ValueKey('ai-tab-settings')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-privacy-enable')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-privacy-enable')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('ai-privacy-test-input')),
        'token sk-1234567890abcdef123456',
      );
      await tester.pumpAndSettle();
      expect(find.text('token [REDACTED:api_key]'), findsNothing);
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-privacy-preview')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-privacy-preview')));
      await tester.pumpAndSettle();
      expect(find.text('token [REDACTED:api_key]'), findsOneWidget);
      expect(privacy['enabled'], isFalse);
      await tester.ensureVisible(find.byKey(const ValueKey('ai-privacy-save')));
      await tester.tap(find.byKey(const ValueKey('ai-privacy-save')));
      await tester.pumpAndSettle();
      expect(privacy['enabled'], isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Phase 9: nested topology tree, auto-group, intent routing and route simulator (wide & narrow)',
    (tester) async {
      final homeDir = Directory.systemTemp.createTempSync('ackwrap-ai-p9-');
      addTearDown(() => homeDir.deleteSync(recursive: true));
      final integrator = AiClientIntegrator(
        homeDirectoryOverride: homeDir,
        binaryProbe: _fixtureInstalled,
      );

      final routes = <Map<String, Object?>>[
        {
          'id': 'r-sonnet',
          'name': 'Claude Sonnet Group',
          'strategy': 'quota',
          'members': [
            {'provider': 'p1', 'model': 'claude-sonnet', 'weight': 1},
          ],
        },
        {
          'id': 'r-root',
          'name': 'Default Smart Route',
          'strategy': 'priority',
          'members': [
            {'route': 'r-sonnet', 'weight': 1},
            {'provider': 'p2', 'model': 'gpt-5', 'weight': 1},
          ],
        },
      ];
      Map<String, Object?> intentCfg = {'enabled': false, 'mode': 'heuristic'};
      bool autoCreated = false;
      Map<String, Object?>? savedIntent;

      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        if (route == ManagementRoute.getAiHistory) {
          return {'recent': [], 'days': []};
        }
        if (route == ManagementRoute.postAiPreview) {
          final map = body as Map;
          if (map['action'] == 'auto_group_preview') {
            return {
              'groups': [
                {
                  'key': 'claude-sonnet',
                  'suggested_name': 'claude-sonnet Group',
                  'strategy': 'priority',
                  'provider_names': ['Provider A', 'Provider B'],
                  'members': [
                    {'provider': 'p1', 'model': 'claude-sonnet', 'weight': 1},
                    {'provider': 'p2', 'model': 'claude-sonnet', 'weight': 1},
                  ],
                  'exists': autoCreated,
                },
              ],
            };
          }
          if (map['action'] == 'route_simulate') {
            return {
              'simulation': {
                'matched_rule': 'Weekday Coding',
                'detected_intent': 'coding',
                'intent_source': 'heuristic',
                'estimated_tokens': 12000,
                'effective_route': 'Default Smart Route',
                'strategy': 'priority',
                'fallback_path': [
                  'Provider A (Acct 1)/claude-sonnet',
                  'Provider B/gpt-5',
                ],
                'candidates': [
                  {
                    'rank': 1,
                    'selected': true,
                    'eliminated': false,
                    'provider_id': 'p1',
                    'provider_name': 'Provider A',
                    'account_id': 'a1',
                    'account_name': 'Acct 1',
                    'model': 'claude-sonnet',
                    'route_path': [
                      'Default Smart Route',
                      'Claude Sonnet Group',
                    ],
                    'state': 'ready',
                    'reason': 'quota remaining 85%',
                    'quota_remaining_pct': 85,
                    'context_window': 200000,
                  },
                  {
                    'rank': 0,
                    'selected': false,
                    'eliminated': true,
                    'provider_id': 'p1',
                    'provider_name': 'Provider A',
                    'account_id': 'a2',
                    'account_name': 'Acct 2',
                    'model': 'claude-sonnet',
                    'route_path': [
                      'Default Smart Route',
                      'Claude Sonnet Group',
                    ],
                    'state': 'paused',
                    'reason': 'manually paused',
                  },
                ],
                'steps': [
                  'intent(heuristic)=coding',
                  'condition match: Weekday Coding -> Default Smart Route',
                  'strategy=priority',
                ],
              },
            };
          }
        }
        if (route == ManagementRoute.postAiWorkspace) {
          final map = body as Map;
          if (map['action'] == 'route_auto_group') {
            autoCreated = true;
            routes.add({
              'id': 'r-auto-1',
              'name': 'claude-sonnet Group',
              'strategy': (map['route'] as Map?)?['strategy'] ?? 'priority',
              'members': [
                {'provider': 'p1', 'model': 'claude-sonnet', 'weight': 1},
                {'provider': 'p2', 'model': 'claude-sonnet', 'weight': 1},
              ],
            });
          } else if (map['action'] == 'intent_settings') {
            savedIntent = Map<String, Object?>.from(map['intent'] as Map);
            intentCfg = savedIntent!;
          }
        }
        return {
          'available': true,
          'running': true,
          'port': 3426,
          'protocol': 'openai',
          'source': 'r-root',
          'instance': 'p9-instance',
          'requests': 1,
          'failed': 0,
          'metered': 1,
          'input_tokens': 100,
          'output_tokens': 50,
          'workspace': {
            'providers': [
              {
                'id': 'p1',
                'name': 'Provider A',
                'protocol': 'openai',
                'models': ['claude-sonnet'],
                'enabled': true,
              },
              {
                'id': 'p2',
                'name': 'Provider B',
                'protocol': 'openai',
                'models': ['claude-sonnet', 'gpt-5'],
                'enabled': true,
              },
            ],
            'routes': routes,
            'settings': {
              'retention_days': 30,
              'condition_rules': [
                {
                  'id': 'c1',
                  'name': 'Weekday Coding',
                  'enabled': true,
                  'weekdays': [1, 2, 3, 4, 5],
                  'project': 'ackrun',
                  'intent': 'coding',
                  'target_source': 'r-root',
                },
              ],
              'intent': intentCfg,
            },
          },
          'telemetry': {
            'strategy': 'priority',
            'route_name': 'Default Smart Route',
            'in_flight': [],
            'members': [
              {
                'seat_key': 'p1|a1|claude-sonnet',
                'provider_id': 'p1',
                'provider_name': 'Provider A',
                'account_id': 'a1',
                'account_name': 'Acct 1',
                'model': 'claude-sonnet',
                'route_name': 'Default Smart Route',
                'route_path': ['Default Smart Route', 'Claude Sonnet Group'],
                'state': 'ready',
                'hits': 3,
                'failed': 0,
                'quota_remaining_pct': 85,
                'context_window': 200000,
              },
            ],
            'tree': [
              {
                'id': 'r-root',
                'kind': 'route',
                'name': 'Default Smart Route',
                'strategy': 'priority',
                'children': [
                  {
                    'id': 'r-sonnet',
                    'kind': 'route',
                    'name': 'Claude Sonnet Group',
                    'strategy': 'quota',
                    'children': [
                      {
                        'id': 'p1|a1|claude-sonnet',
                        'kind': 'target',
                        'name': 'Provider A',
                        'account_name': 'Acct 1',
                        'model': 'claude-sonnet',
                        'state': 'ready',
                        'quota_remaining_pct': 85,
                        'context_window': 200000,
                      },
                    ],
                  },
                ],
              },
            ],
            'decisions': [
              {
                'time': 1700000000000,
                'client': 'codex',
                'route': 'Default Smart Route',
                'strategy': 'priority',
                'selected_provider': 'Provider A',
                'selected_account': 'Acct 1',
                'selected_model': 'claude-sonnet',
                'route_path': ['Default Smart Route', 'Claude Sonnet Group'],
                'detected_intent': 'coding',
                'matched_rule': 'Weekday Coding',
                'attempts': 1,
                'status': 200,
                'duration_ms': 120,
                'steps': [
                  'strategy=priority',
                  'attempt 1: Provider A (Acct 1)/claude-sonnet -> 200',
                ],
              },
            ],
          },
        };
      }

      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AckwrapToastHost(
              child: AiWorkbenchPage(call: call, clientIntegrator: integrator),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('ai-tab-routes')));
      await tester.pumpAndSettle();

      // 1. Verify nested topology tree, account name, quota badge, and advanced condition tags.
      expect(find.textContaining('Acct 1'), findsWidgets);
      expect(find.textContaining('85%'), findsWidgets);
      expect(find.textContaining('proj:ackrun'), findsOneWidget);

      // 2. Auto-group dialog detects shared model and creates a group.
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-route-autogroup-btn')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-route-autogroup-btn')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('ai-autogroup-item-claude-sonnet')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('ai-autogroup-create-claude-sonnet')),
      );
      await tester.pumpAndSettle();
      expect(autoCreated, isTrue);
      await tester.tap(find.text(strings.aiClose));
      await tester.pumpAndSettle();

      // 3. Intent classification routing toggle + save.
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-intent-enable-switch')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-intent-enable-switch')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('ai-intent-save')));
      await tester.tap(find.byKey(const ValueKey('ai-intent-save')));
      await tester.pumpAndSettle();
      expect(savedIntent?['enabled'], isTrue);
      expect(savedIntent?['mode'], 'heuristic');

      // 4. Full Route Simulator renders failover path, selected #1 and eliminated paused member.
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-route-simulator-btn')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-route-simulator-btn')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('ai-sim-prompt')),
        'refactor Go function',
      );
      await tester.tap(find.byKey(const ValueKey('ai-sim-run-btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('quota remaining 85%'), findsOneWidget);
      expect(find.textContaining('manually paused'), findsOneWidget);
      expect(
        find.textContaining('1. Provider A (Acct 1)/claude-sonnet'),
        findsOneWidget,
      );
      await tester.tap(find.text(strings.aiClose));
      await tester.pumpAndSettle();

      // 5. Verify narrow 380px width renders cleanly without overflow exceptions.
      tester.view.physicalSize = const Size(380, 840);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Phase 14: mask_restore privacy, compaction condition, api_format, and open catalog sync',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final homeDir = Directory.systemTemp.createTempSync('ackwrap_ai_p14_');
      addTearDown(() => homeDir.deleteSync(recursive: true));
      final integrator = AiClientIntegrator(
        homeDirectoryOverride: homeDir,
        binaryProbe: _fixtureInstalled,
      );

      Map<String, dynamic>? savedPrivacy;
      Map<String, dynamic>? savedSpec;
      List<dynamic>? syncedCatalog;
      var catalogPreviews = 0;
      bool sawCompactSim = false;

      final workspace = {
        'providers': [
          {
            'id': 'p1',
            'name': 'OpenAI',
            'protocol': 'openai',
            'base_url': 'https://api.openai.com/v1',
            'enabled': true,
            'has_key': true,
            'models': ['gpt-5'],
            'model_catalog': [
              {
                'id': 'gpt-5',
                'api_format': 'responses',
                'context_window': 200000,
              },
            ],
          },
        ],
        'routes': <Map<String, dynamic>>[],
        'settings': {
          'retention_days': 30,
          'condition_rules': [
            {
              'id': 'c-compact',
              'name': 'Compact Cheap',
              'enabled': true,
              'is_compact': true,
              'target_source': 'p1',
              'target_model': 'gpt-5',
            },
          ],
          'privacy': {
            'enabled': true,
            'action': 'mask_restore',
            'builtin_api_keys': true,
          },
        },
      };

      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        final b = body is Map ? Map<String, dynamic>.from(body) : const {};
        if (route == ManagementRoute.postAiPreview) {
          switch (b['action']) {
            case 'privacy_preview':
              return {
                'blocked': false,
                'hits': ['email_phone'],
                'value': 'contact [[ACKM_1a2b_1]]',
                'restored': 'contact ops@example.com',
                'masked_count': 1,
              };
            case 'catalog_sync_preview':
              catalogPreviews++;
              return {
                'catalog_sync': {
                  'catalog_revision': 'preview-$catalogPreviews',
                  'source': 'https://openrouter.ai/api/v1/models',
                  'provider_id': 'p1',
                  'provider_name': 'OpenAI',
                  'fetched_count': 1,
                  'matched_count': 1,
                  'changed_count': 1,
                  'items': [
                    {
                      'model_id': 'gpt-5',
                      'remote_id': 'openai/gpt-5',
                      'changed': true,
                      'current': {'id': 'gpt-5', 'context_window': 200000},
                      'proposed': {
                        'id': 'gpt-5',
                        'context_window': 400000,
                        'supports_vision': true,
                        'price_fields': ['input', 'output'],
                        'input_price': 1.25,
                        'output_price': 10.0,
                      },
                    },
                  ],
                },
              };
            case 'route_simulate':
              final sim = b['simulation'] as Map? ?? const {};
              sawCompactSim = sim['is_compact'] == true;
              return {
                'simulation': {
                  'matched_rule': 'Compact Cheap',
                  'effective_route': 'OpenAI',
                  'strategy': 'priority',
                  'estimated_tokens': 120,
                  'fallback_path': ['OpenAI/gpt-5'],
                  'candidates': [
                    {
                      'rank': 1,
                      'selected': true,
                      'eliminated': false,
                      'provider_id': 'p1',
                      'provider_name': 'OpenAI',
                      'model': 'gpt-5',
                      'api_format': 'responses',
                      'state': 'ready',
                      'reason': 'priority order',
                    },
                  ],
                  'steps': ['condition match: Compact Cheap -> OpenAI'],
                },
              };
          }
        }
        if (route == ManagementRoute.postAiWorkspace) {
          switch (b['action']) {
            case 'privacy_settings':
              savedPrivacy = Map<String, dynamic>.from(b['privacy'] as Map);
              break;
            case 'model_spec':
              savedSpec = Map<String, dynamic>.from(b['model_spec'] as Map);
              break;
            case 'catalog_sync_apply':
              expect(b['catalog_revision'], 'preview-$catalogPreviews');
              if (catalogPreviews == 1) {
                throw const ApiException(
                  'stale',
                  code: 'AI_PLAN_CHANGED',
                  statusCode: 409,
                );
              }
              syncedCatalog = List<dynamic>.from(b['model_catalog'] as List);
              break;
          }
        }
        if (route == ManagementRoute.getAiHistory ||
            route == ManagementRoute.postAiHistory) {
          return {'days': const [], 'recent': const []};
        }
        return {
          'available': true,
          'running': true,
          'port': 3426,
          'source': 'p1',
          'model': 'gpt-5',
          'protocol': 'openai',
          'instance': 'inst-p14',
          'workspace': workspace,
          'telemetry': {
            'privacy': {'scanned': 3, 'redacted': 2, 'restored': 2, 'blocked': 0},
          },
        };
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AckwrapToastHost(
              child: AiWorkbenchPage(call: call, clientIntegrator: integrator),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Models tab shows api:responses tag and open catalog sync flow.
      await tester.tap(find.byKey(const ValueKey('ai-tab-models')));
      await tester.pumpAndSettle();
      expect(find.text('api:responses'), findsOneWidget);

      // Open model spec editor and verify api_format choice works.
      await tester.tap(find.byIcon(Icons.tune_rounded).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-model-format-chat')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.aiSave));
      await tester.pumpAndSettle();
      expect(savedSpec?['api_format'], 'chat');

      // Opening the dialog previews prices automatically. Applying still
      // requires the reviewed revision.
      await tester.tap(find.byKey(const ValueKey('ai-catalog-sync-btn')));
      await tester.pumpAndSettle();
      expect(catalogPreviews, 1);
      expect(find.byKey(const ValueKey('ai-catalog-sync-item-gpt-5')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ai-catalog-sync-apply')));
      await tester.pumpAndSettle();
      expect(syncedCatalog, isNull);
      expect(find.text(strings.aiCatalogSyncChanged), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-catalog-sync-apply')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('ai-catalog-sync-fetch')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('ai-catalog-sync-url')),
        'https://catalog.invalid/models',
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-catalog-sync-apply')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('ai-catalog-sync-fetch')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-catalog-sync-apply')));
      await tester.pumpAndSettle();
      expect(catalogPreviews, 3);
      expect(syncedCatalog, isNotNull);
      expect((syncedCatalog!.first as Map)['context_window'], 400000);

      // 2. Routes tab shows compaction condition badge and simulator is_compact toggle + api_format badge.
      await tester.tap(find.byKey(const ValueKey('ai-tab-routes')));
      await tester.pumpAndSettle();
      expect(find.text(strings.aiCondIsCompact), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-route-simulator-btn')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-route-simulator-btn')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-sim-compact-chip')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-sim-compact-chip')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-sim-run-btn')));
      await tester.pumpAndSettle();
      expect(sawCompactSim, isTrue);
      expect(find.text('api:responses'), findsOneWidget);
      await tester.tap(find.text(strings.aiClose));
      await tester.pumpAndSettle();

      // 3. Settings tab shows mask_restore mode, restored counter, and restored preview.
      await tester.tap(find.byKey(const ValueKey('ai-tab-settings')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-privacy-mode-mask-restore')),
      );
      await tester.tap(
        find.byKey(const ValueKey('ai-privacy-mode-mask-restore')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('ai-privacy-test-input')),
        'contact ops@example.com',
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-privacy-preview')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-privacy-preview')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('ai-privacy-restored-preview')),
        findsOneWidget,
      );
      await tester.ensureVisible(find.byKey(const ValueKey('ai-privacy-save')));
      await tester.tap(find.byKey(const ValueKey('ai-privacy-save')));
      await tester.pumpAndSettle();
      expect(savedPrivacy?['action'], 'mask_restore');

      // 4. Verify narrow 380px width renders cleanly with 0 exceptions.
      tester.view.physicalSize = const Size(380, 840);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Phase 15: AWS SigV4 account editor and opt-in local subscription import (wide & narrow)',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final homeDir = Directory.systemTemp.createTempSync('ackwrap_ai_p15_');
      addTearDown(() => homeDir.deleteSync(recursive: true));

      // Create synthetic local CLI login files (never real user creds).
      final sep = Platform.pathSeparator;
      String token(int expiry) =>
          'test.${base64Url.encode(utf8.encode(jsonEncode({'exp': expiry})))}.test';
      final future = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
      final openCode = Directory('${homeDir.path}/.local/share/opencode')
        ..createSync(recursive: true);
      File('${openCode.path}/auth.json').writeAsStringSync(jsonEncode({
        'deepseek': {'type': 'api', 'key': 'fixture-opencode-key'},
        'unknown': {'type': 'api', 'key': 'fixture-unrecognized'},
        'anthropic': {'type': 'oauth', 'access': 'fixture-plugin-session'},
      }));
      Directory('${homeDir.path}$sep.codex').createSync(recursive: true);
      File('${homeDir.path}/.codex/models_cache.json').writeAsStringSync(
        jsonEncode({'models': [
          {'slug': 'fixture-local'},
          {'slug': 'hidden-model', 'visibility': 'hide'},
        ]}),
      );
      File('${homeDir.path}$sep.codex${sep}auth.json').writeAsStringSync(
        jsonEncode({
          'tokens': {
            'access_token': token(future),
            'id_token': token(1),
            'account_id': 'acct_synth_1',
          },
        }),
      );
      Directory('${homeDir.path}$sep.claude').createSync(recursive: true);
      File('${homeDir.path}$sep.claude$sep.credentials.json').writeAsStringSync(
        jsonEncode({
          'claudeAiOauth': {
            'accessToken': 'synthetic-claude-secret-token',
            'subscriptionType': 'pro',
            'expiresAt': DateTime.now()
                .add(const Duration(hours: 2))
                .millisecondsSinceEpoch,
          },
        }),
      );
      Directory(
        '${homeDir.path}$sep.config${sep}github-copilot',
      ).createSync(recursive: true);
      File(
        '${homeDir.path}$sep.config${sep}github-copilot${sep}apps.json',
      ).writeAsStringSync(
        jsonEncode({
          'github.com:Iv1.test': {
            'oauth_token': 'synthetic-copilot-secret-token',
            'user': 'octocat',
          },
        }),
      );

      final integrator = AiClientIntegrator(
        homeDirectoryOverride: homeDir,
        binaryProbe: _fixtureInstalled,
      );
      final savedAccounts = <Map<String, dynamic>>[];
      final fetched = <String>[];
      final providersList = <Map<String, dynamic>>[
        {
          'id': 'p-bedrock',
          'name': 'AWS Bedrock',
          'protocol': 'anthropic',
          'base_url': 'https://bedrock-runtime.us-east-1.amazonaws.com',
          'enabled': true,
          'has_key': false,
          'requires_account': true,
          'models': ['anthropic.claude-sonnet-4-5-v1:0'],
          'accounts': <Map<String, dynamic>>[],
        },
      ];

      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        final b = body is Map
            ? Map<String, dynamic>.from(body)
            : <String, dynamic>{};
        if (route == ManagementRoute.postAiWorkspace) {
          if (b['action'] == 'account_import') {
            final p = Map<String, dynamic>.from(b['provider'] as Map);
            savedAccounts.add(b);
            providersList.add({
              'id': 'p-new-${providersList.length}',
              'enabled': true,
              'has_key': true,
              'accounts': [{...b['account'] as Map, 'enabled': true}],
              ...p,
            });
          } else if (b['action'] == 'account_save') {
            savedAccounts.add(b);
          }
        }
        if (route == ManagementRoute.postAiTestProvider) {
          expect(b['sync_models'], isTrue);
          fetched.add(b['id'] as String);
          return {'ok': true, 'models': ['fixture-remote'], 'model_count': 1};
        }
        if (route == ManagementRoute.getAiHistory ||
            route == ManagementRoute.postAiHistory) {
          return {'days': const [], 'recent': const []};
        }
        return {
          'available': true,
          'running': false,
          'workspace': {
            'providers': providersList,
            'routes': const [],
            'settings': {'retention_days': 30},
          },
        };
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AckwrapToastHost(
              child: AiWorkbenchPage(call: call, clientIntegrator: integrator),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Providers tab.
      await tester.tap(find.byKey(const ValueKey('ai-tab-providers')));
      await tester.pumpAndSettle();

      // 1. Add an AWS SigV4 account on Bedrock provider.
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-add-account-p-bedrock')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-add-account-p-bedrock')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('ai-account-name')),
        'Bedrock Prod',
      );
      await tester.tap(find.byKey(const ValueKey('ai-account-kind-aws_sigv4')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('ai-aws-access-key')),
        'AKIA123',
      );
      await tester.enterText(
        find.byKey(const ValueKey('ai-aws-secret-key')),
        'SECRET456',
      );
      await tester.enterText(
        find.byKey(const ValueKey('ai-aws-region')),
        'us-west-2',
      );
      await tester.tap(find.byKey(const ValueKey('ai-account-save-submit')));
      await tester.pumpAndSettle();
      expect(savedAccounts.length, 1);
      expect(
        (savedAccounts.first['account'] as Map)['kind'],
        'aws_sigv4',
      );
      expect(savedAccounts.first['api_key'], contains('"region":"us-west-2"'));

      // The scan button opens the redacted preview. Nothing is saved yet.
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-import-subscriptions-btn')),
      );
      await tester.tap(
        find.byKey(const ValueKey('ai-import-subscriptions-btn')),
      );
      for (var i = 0; i < 100 &&
          find.byKey(const ValueKey('ai-sub-item-codex')).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pumpAndSettle();
      expect(savedAccounts, hasLength(1));
      expect(find.byKey(const ValueKey('ai-sub-item-opencode-deepseek')), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-sub-item-opencode-unknown')), findsNothing);
      expect(find.byKey(const ValueKey('ai-sub-item-opencode-anthropic')), findsNothing);
      expect(find.byKey(const ValueKey('ai-sub-item-codex')), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-sub-item-claude')), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-sub-item-copilot')), findsOneWidget);
      // Verify raw secrets are NEVER rendered anywhere in UI.
      expect(find.textContaining(token(future)), findsNothing);
      expect(find.textContaining('fixture-opencode-key'), findsNothing);
      expect(
        find.textContaining('synthetic-claude-secret-token'),
        findsNothing,
      );
      expect(
        find.textContaining('synthetic-copilot-secret-token'),
        findsNothing,
      );

      tester.view.physicalSize = const Size(380, 840);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('ai-sub-apply-btn')));
      await tester.pumpAndSettle();
      expect(savedAccounts.length, 5);
      expect(fetched, hasLength(4));
      expect(fetched.toSet(), hasLength(4));
      expect((savedAccounts[1]['account'] as Map)['expires_at'], future * 1000);
      expect((savedAccounts[1]['provider'] as Map)['models'], ['fixture-local']);
      final kinds = savedAccounts
          .map((e) => (e['account'] as Map)['kind'])
          .toSet();
      expect(
        kinds,
        containsAll(['aws_sigv4', 'cli_codex', 'cli_claude', 'cli_copilot', 'api_key']),
      );

      // The providers list also remains usable at narrow width.
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'UX polish: client integrator reuses existing gateway key only for matching port',
    () async {
      final home = Directory.systemTemp.createTempSync('ackwrap_ux_key_reuse_');
      addTearDown(() => home.deleteSync(recursive: true));
      final integrator = AiClientIntegrator(
        homeDirectoryOverride: home,
        binaryProbe: _fixtureInstalled,
      );

      // First attach Claude Code with an explicit gateway access key.
      final initialPlan = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.claudeCode,
          mode: AiClientMode.gateway,
          model: 'claude-sonnet-4-5',
          gatewayRunning: true,
          gatewayProtocol: 'anthropic',
          gatewayPort: 3426,
          gatewayAccessKey: 'ak-synthetic-saved-gw-key-9999',
        ),
      );
      expect(initialPlan.canApply, isTrue);
      await integrator.apply(initialPlan);

      // Re-previewing after restart (gatewayAccessKey == null) on same port succeeds
      // and keeps the original key while redacting it in preview output.
      final reusedPlan = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.claudeCode,
          mode: AiClientMode.gateway,
          model: 'claude-opus-4-6',
          slotModels: {'opus': 'claude-opus-4-6'},
          gatewayRunning: true,
          gatewayProtocol: 'anthropic',
          gatewayPort: 3426,
          gatewayAccessKey: null,
        ),
      );
      expect(reusedPlan.canApply, isTrue);
      expect(reusedPlan.files.single.afterRedacted, isNot(contains('ak-synthetic-saved-gw-key-9999')));
      await integrator.apply(reusedPlan);
      final settings = File('${home.path}${Platform.pathSeparator}.claude${Platform.pathSeparator}settings.json').readAsStringSync();
      expect(settings, contains('ak-synthetic-saved-gw-key-9999'));
      expect(settings, contains('claude-opus-4-6'));

      // Changing to a different port with null key must still block with missingGatewayKey.
      final wrongPortPlan = await integrator.preview(
        const AiClientApplyRequest(
          client: AiCliClient.claudeCode,
          mode: AiClientMode.gateway,
          model: 'claude-opus-4-6',
          gatewayRunning: true,
          gatewayProtocol: 'anthropic',
          gatewayPort: 4444,
          gatewayAccessKey: null,
        ),
      );
      expect(wrongPortPlan.canApply, isFalse);
      expect(wrongPortPlan.blockingIssue, AiClientConflictKind.missingGatewayKey);
    },
  );

  testWidgets(
    'UX polish: nested route picker, mask_restore persistence, stay on tab when switching, cloud preset hint and Claude slots dialog',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1100, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final home = Directory.systemTemp.createTempSync('ackwrap_ux_polish_ui_');
      addTearDown(() => home.deleteSync(recursive: true));
      final sep = Platform.pathSeparator;
      final codexSess = File(
        '${home.path}$sep.codex${sep}sessions${sep}2026${sep}12${sep}rollout-ux.jsonl',
      )..parent.createSync(recursive: true);
      codexSess.writeAsStringSync(
        '${jsonEncode({'type': 'session_meta', 'payload': {'id': 'ux-sess-1', 'cwd': '/work/demo'}})}\n'
        '${jsonEncode({'type': 'event_msg', 'payload': {'type': 'user_message', 'message': 'UX test thread'}})}\n',
      );

      String activeSource = 'p1';
      String? activeModel = 'gpt-5';
      Map<String, dynamic> privacy = {
        'enabled': true,
        'action': 'mask_restore',
        'builtin_api_keys': true,
        'builtin_private_keys': false,
        'builtin_email_phone': true,
        'custom_rules': [],
      };
      int switchCalls = 0;

      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        final req = body is Map ? Map<String, dynamic>.from(body) : const <String, dynamic>{};
        if (route == ManagementRoute.getAiHistory) {
          return {'days': [], 'recent': [], 'by_client': []};
        }
        if (route == ManagementRoute.postAiHistory) {
          if (req['view'] == 'sessions') {
            return {'sessions': {'total': 0, 'unassigned': 0, 'items': [], 'summary': {}}};
          }
          return {'recent': []};
        }
        if (route == ManagementRoute.postAiSwitch) {
          switchCalls++;
          activeSource = req['source'] as String? ?? activeSource;
          activeModel = req['model'] as String?;
        } else if (route == ManagementRoute.postAiWorkspace &&
            req['action'] == 'privacy_settings') {
          privacy = Map<String, dynamic>.from(req['privacy'] as Map);
        }
        return {
          'available': true,
          'running': true,
          'instance': 'inst-ux',
          'switch_revision': 'rev-$switchCalls',
          'port': 3426,
          'protocol': 'openai',
          'source': activeSource,
          'model': ?activeModel,
          'workspace': {
            'providers': [
              {
                'id': 'p1',
                'name': 'OpenAI',
                'protocol': 'openai',
                'base_url': 'https://api.openai.com/v1',
                'enabled': true,
                'has_key': true,
                'models': ['gpt-5', 'claude-opus-4-6'],
              },
            ],
            'routes': [
              {
                'id': 'r_child',
                'name': 'Child Group',
                'strategy': 'priority',
                'members': [
                  {'provider': 'p1', 'model': 'gpt-5', 'weight': 1},
                ],
              },
              {
                'id': 'r_parent',
                'name': 'Nested Parent Group',
                'strategy': 'priority',
                'members': [
                  {'route': 'r_child', 'weight': 1},
                ],
              },
            ],
            'settings': {
              'retention_days': 30,
              'privacy': privacy,
            },
          },
        };
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.light),
          home: Scaffold(
            body: AiWorkbenchPage(
              call: call,
              clientIntegrator: AiClientIntegrator(
                homeDirectoryOverride: home,
                binaryProbe: _fixtureInstalled,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Nested route group is selectable in global model picker and switching while running stays on Overview tab.
      await tester.tap(find.byKey(const ValueKey('ai-overview-quick-switch')));
      await tester.pumpAndSettle();
      final nestedTile = find.byKey(const ValueKey('ai-picker-route-r_parent'));
      expect(nestedTile, findsOneWidget);
      await tester.tap(nestedTile);
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.aiSwitch).last);
      await tester.pumpAndSettle();
      expect(switchCalls, 1);
      expect(activeSource, 'r_parent');
      // Still on Overview tab (quick switch button remains visible, did not force-jump to Clients tab).
      expect(find.byKey(const ValueKey('ai-overview-quick-switch')), findsOneWidget);

      // 2. Privacy card preserves saved mask_restore mode on open and displays unsaved badge when edited.
      await tester.tap(find.byKey(const ValueKey('ai-tab-settings')));
      await tester.pumpAndSettle();
      final maskChoice = tester.widget<AckwrapChoice>(
        find.byKey(const ValueKey('ai-privacy-mode-mask-restore')),
      );
      expect(maskChoice.selected, isTrue);
      await tester.ensureVisible(find.byKey(const ValueKey('ai-privacy-api-keys')));
      await tester.tap(find.byKey(const ValueKey('ai-privacy-api-keys')));
      await tester.pumpAndSettle();
      expect(find.text(strings.aiUnsavedChanges), findsOneWidget);

      // 3. Local sessions toggle persists across tab switches.
      await tester.ensureVisible(find.byKey(const ValueKey('ai-tab-sessions')));
      await tester.tap(find.byKey(const ValueKey('ai-tab-sessions')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('ai-local-sessions-enable')));
      await tester.tap(find.byKey(const ValueKey('ai-local-sessions-enable')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-local-session-ux-sess-1')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('ai-tab-overview')));
      await tester.tap(find.byKey(const ValueKey('ai-tab-overview')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('ai-tab-sessions')));
      await tester.tap(find.byKey(const ValueKey('ai-tab-sessions')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-local-session-ux-sess-1')), findsOneWidget);

      // 4. Vertex AI preset shows cloud account + URL placeholder guidance.
      await tester.ensureVisible(find.byKey(const ValueKey('ai-tab-providers')));
      await tester.tap(find.byKey(const ValueKey('ai-tab-providers')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.aiProviderAdd));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('ai-preset-gcp_vertex')));
      await tester.tap(find.byKey(const ValueKey('ai-preset-gcp_vertex')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-preset-cloud-hint')), findsOneWidget);
      await tester.tap(find.text(strings.cancel));
      await tester.pumpAndSettle();

      // 5. Claude Code configure dialog exposes Opus/Sonnet/Haiku slots & optional named gateway key field.
      await tester.ensureVisible(find.byKey(const ValueKey('ai-tab-clients')));
      await tester.tap(find.byKey(const ValueKey('ai-tab-clients')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('ai-cli-config-claude')));
      await tester.tap(find.byKey(const ValueKey('ai-cli-config-claude')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-cli-gateway-key-input')), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-cli-dialog-slot-opus')), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-cli-dialog-slot-sonnet')), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-cli-dialog-slot-haiku')), findsOneWidget);
      await tester.tap(find.text(strings.aiCancel));
      await tester.pumpAndSettle();

      // 6. Wide layout keeps refresh button pinned on the top-right row; narrow layout collapses to single row with menu popup.
      await tester.ensureVisible(find.byKey(const ValueKey('ai-tab-overview')));
      await tester.pumpAndSettle();
      final firstTabRect = tester.getRect(find.byKey(const ValueKey('ai-tab-overview')));
      final refreshRect = tester.getRect(find.byKey(const ValueKey('ai-refresh-btn')));
      expect(refreshRect.left, greaterThan(firstTabRect.right));
      expect((refreshRect.top - firstTabRect.top).abs(), lessThan(12));
      expect(find.byKey(const ValueKey('ai-nav-menu')), findsNothing);

      tester.view.physicalSize = const Size(380, 840);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('ai-nav-menu')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-nav-menu')), findsOneWidget);
      final narrowTabRect = tester.getRect(find.byKey(const ValueKey('ai-tab-overview')));
      final narrowRefreshRect = tester.getRect(find.byKey(const ValueKey('ai-refresh-btn')));
      expect((narrowRefreshRect.center.dy - narrowTabRect.center.dy).abs(), lessThan(8));
      await tester.tap(find.byKey(const ValueKey('ai-nav-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-nav-menu-settings')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-privacy-card')), findsOneWidget);

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Local agents analytics, session preview, draft auto-fetch models and local service import',
    (tester) async {
      final home = Directory.systemTemp.createTempSync('ackwrap_auto_ux_');
      addTearDown(() => home.deleteSync(recursive: true));
      final codexFile = File(
        '${home.path}/.codex/sessions/2026/05/02/rollout-auto-1.jsonl',
      );
      codexFile.parent.createSync(recursive: true);
      codexFile.writeAsStringSync(
        [
          jsonEncode({
            'type': 'session_meta',
            'payload': {
              'id': 'auto-sess-1',
              'cwd': '/work/ackrun',
              'git': {'branch': 'feat/zero-config'},
            },
          }),
          jsonEncode({
            'type': 'turn_context',
            'payload': {'model': 'gpt-5'},
          }),
          jsonEncode({
            'type': 'event_msg',
            'payload': {
              'type': 'user_message',
              'message': 'Inspect local agents without proxy',
            },
          }),
          jsonEncode({
            'type': 'event_msg',
            'payload': {
              'type': 'agent_message',
              'message': 'Parsed branch usage and preview messages locally.',
            },
          }),
          jsonEncode({
            'type': 'event_msg',
            'payload': {
              'type': 'token_count',
              'info': {
                'total_token_usage': {
                  'input_tokens': 12000,
                  'cached_input_tokens': 2000,
                  'output_tokens': 3000,
                },
              },
            },
          }),
        ].join('\n'),
      );

      final savedProviders = <Map<String, dynamic>>[];
      final draftProbeCalls = <Map<String, dynamic>>[];
      final status = <String, dynamic>{
        'available': true,
        'running': false,
        'workspace': {
          'providers': <Map<String, dynamic>>[],
          'routes': <Map<String, dynamic>>[],
          'settings': {
            'retention_days': 30,
            'gateway_keys': [],
            'client_bindings': {},
            'profiles': [],
          },
        },
      };

      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        if (route == ManagementRoute.getAiStatus) return status;
        if (route == ManagementRoute.postAiHistory ||
            route == ManagementRoute.getAiHistory) {
          return {'days': [], 'recent': []};
        }
        if (route == ManagementRoute.postAiPreview) {
          return {'options': []};
        }
        if (route == ManagementRoute.postAiTestProvider) {
          final m = Map<String, dynamic>.from(body as Map);
          draftProbeCalls.add(m);
          return {
            'ok': true,
            'kind': 'directory',
            'latency_ms': 42,
            'model_count': 2,
            'models': ['gpt-5', 'claude-sonnet-4-5'],
          };
        }
        if (route == ManagementRoute.postAiWorkspace) {
          final m = Map<String, dynamic>.from(body as Map);
          if (m['action'] == 'provider') {
            final p = Map<String, dynamic>.from(m['provider'] as Map);
            p['id'] ??= 'p-${savedProviders.length + 1}';
            savedProviders.add(p);
            final list = List<Map<String, dynamic>>.from(
              (status['workspace'] as Map)['providers'] as List,
            )..add(p);
            (status['workspace'] as Map)['providers'] = list;
          }
          return status;
        }
        return {};
      }

      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AiWorkbenchPage(
              call: call,
              clientIntegrator: AiClientIntegrator(
                homeDirectoryOverride: home,
                binaryProbe: _fixtureInstalled,
              ),
              localModelServicesProbe: () async => const [
                AiLocalModelService(
                  id: 'ollama',
                  name: 'Ollama',
                  protocol: 'openai',
                  baseUrl: 'http://127.0.0.1:11434/v1',
                  models: ['qwen3:14b', 'deepseek-r1:8b'],
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Overview shows local agents card even when gateway is stopped & no providers exist.
      expect(find.byKey(const ValueKey('ai-overview-local-agents')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('ai-overview-local-scan')));
      await tester.tap(find.byKey(const ValueKey('ai-overview-local-scan')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('ai-overview-branch-feat/zero-config')),
        findsOneWidget,
      );

      // 2. Usage tab shows local agents breakdown by Git branch & drills down to Sessions.
      await tester.ensureVisible(find.byKey(const ValueKey('ai-tab-usage')));
      await tester.tap(find.byKey(const ValueKey('ai-tab-usage')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-local-usage-card')), findsOneWidget);
      final branchBucket = find.byKey(
        const ValueKey('ai-local-bucket-branch-feat/zero-config'),
      );
      expect(branchBucket, findsOneWidget);
      await tester.ensureVisible(branchBucket);
      await tester.tap(branchBucket);
      await tester.pumpAndSettle();

      // 3. Drilled into Sessions tab with branch filter applied; open local session preview dialog.
      expect(find.byKey(const ValueKey('ai-local-session-auto-sess-1')), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-local-session-preview-auto-sess-1')),
      );
      await tester.tap(
        find.byKey(const ValueKey('ai-local-session-preview-auto-sess-1')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('ai-local-session-preview-dialog')),
        findsOneWidget,
      );
      expect(
        find.textContaining('Parsed branch usage and preview messages locally.'),
        findsOneWidget,
      );
      await tester.tap(find.text(strings.close));
      await tester.pumpAndSettle();

      // 4. Providers tab: auto-fetch models in draft provider dialog without manual model typing.
      await tester.ensureVisible(find.byKey(const ValueKey('ai-tab-providers')));
      await tester.tap(find.byKey(const ValueKey('ai-tab-providers')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.aiProviderAdd));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-provider-advanced-toggle')), findsOneWidget);
      // Fill name, URL, key and click auto-fetch models.
      await tester.enterText(find.byType(TextField).first, 'My Relay');
      await tester.enterText(
        find.byKey(const ValueKey('ai-url')),
        'https://relay.example.invalid/v1',
      );
      await tester.enterText(
        find.byKey(const ValueKey('ai-secret')),
        'sk-test-auto-fetch',
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-provider-fetch-models')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-provider-fetch-models')));
      await tester.pumpAndSettle();
      expect(draftProbeCalls, isNotEmpty);
      expect(draftProbeCalls.last['base_url'], 'https://relay.example.invalid/v1');
      await tester.tap(find.text(strings.aiSave));
      await tester.pumpAndSettle();
      expect(savedProviders.length, 1);
      expect(savedProviders.first['models'], ['gpt-5', 'claude-sonnet-4-5']);
      expect((savedProviders.first['model_catalog'] as List).length, 2);

      // 5. Discover & one-click import local Ollama model server.
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-scan-local-services-btn')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-scan-local-services-btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-local-services-dialog')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ai-local-service-add-ollama')));
      await tester.pumpAndSettle();
      expect(savedProviders.length, 2);
      expect(savedProviders.last['name'], 'Ollama');
      expect(savedProviders.last['models'], ['qwen3:14b', 'deepseek-r1:8b']);

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Catalog sync preset sources and backup source fallback retry', (
    tester,
  ) async {
    final home = Directory.systemTemp.createTempSync('ackwrap_catalog_sync_');
    addTearDown(() => home.deleteSync(recursive: true));
    final seenUrls = <String>[];
    final status = <String, dynamic>{
      'available': true,
      'running': false,
      'workspace': {
        'providers': [
          {
            'id': 'p1',
            'name': 'DeepSeek',
            'protocol': 'openai',
            'base_url': 'https://api.deepseek.com/v1',
            'enabled': true,
            'has_key': true,
            'models': ['deepseek-chat'],
            'model_catalog': [],
          },
        ],
        'routes': [],
        'settings': {'retention_days': 30},
      },
    };

    Future<Object?> call(
      ManagementRoute route, {
      Object? body,
      Map<String, String>? query,
    }) async {
      if (route == ManagementRoute.getAiStatus) return status;
      if (route == ManagementRoute.postAiHistory ||
          route == ManagementRoute.getAiHistory) {
        return {'days': [], 'recent': []};
      }
      if (route == ManagementRoute.postAiPreview) {
        final b = Map<String, dynamic>.from(body as Map);
        if (b['action'] == 'catalog_sync_preview') {
          final url = b['sample'] as String? ?? '';
          seenUrls.add(url);
          if (seenUrls.length == 1) {
            throw const ApiException(
              'Catalog unreachable',
              code: 'AI_CATALOG_FAILED',
              statusCode: 502,
            );
          }
          return {
            'catalog_sync': {
              'catalog_revision': 'rev-fallback',
              'source': url,
              'provider_id': 'p1',
              'provider_name': 'DeepSeek',
              'fetched_count': 10,
              'matched_count': 1,
              'changed_count': 1,
              'items': [
                {
                  'model_id': 'deepseek-chat',
                  'remote_id': 'deepseek-chat',
                  'changed': true,
                  'current': {'id': 'deepseek-chat'},
                  'proposed': {
                    'id': 'deepseek-chat',
                    'context_window': 128000,
                    'input_price': 0.27,
                    'output_price': 1.1,
                  },
                },
              ],
            },
          };
        }
      }
      return status;
    }

    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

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

    await tester.tap(find.byKey(const ValueKey('ai-tab-models')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-catalog-sync-btn')));
    await tester.pumpAndSettle();

    // The default source falls back automatically. Choosing a specific source
    // previews it immediately and preserves manual switching.
    expect(seenUrls, ['', 'https://openrouter.ai/api/v1/models']);
    tester.view.physicalSize = const Size(380, 840);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = const Size(1280, 900);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ai-catalog-source-models_dev')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-catalog-source-openrouter')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-catalog-source-litellm_cdn')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-catalog-source-litellm_github')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ai-catalog-source-litellm_cdn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-catalog-source-litellm_github')));
    await tester.pumpAndSettle();
    expect(seenUrls.length, 4);
    expect(seenUrls[2], contains('cdn.jsdelivr.net'));
    expect(seenUrls[3], contains('raw.githubusercontent.com'));
    expect(
      find.byKey(const ValueKey('ai-catalog-sync-item-deepseek-chat')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Backend local_agents_scan and preview populate remote/Linux OpenCode DB sessions',
    (tester) async {
      final home = Directory.systemTemp.createTempSync('ackwrap_opencode_db_');
      addTearDown(() => home.deleteSync(recursive: true));
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final previewCalls = <Map<String, dynamic>>[];
      final status = <String, dynamic>{
        'available': true,
        'running': false,
        'workspace': {
          'providers': [],
          'routes': [],
          'settings': {'retention_days': 30},
        },
      };

      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        if (route == ManagementRoute.getAiStatus) return status;
        if (route == ManagementRoute.postAiHistory ||
            route == ManagementRoute.getAiHistory) {
          return {'days': [], 'recent': []};
        }
        if (route == ManagementRoute.postAiPreview) {
          final b = Map<String, dynamic>.from(body as Map);
          if (b['action'] == 'local_agents_scan') {
            return {
              'local_agents': {
                'homes': 1,
                'sessions': [
                  {
                    'client': 'opencode',
                    'session_id': 'ses_linux_db',
                    'title': 'Inspect Linux OpenCode projects',
                    'project_name': 'Browser',
                    'project_path': '/home/sunny/code/Browser',
                    'git_branch': 'main',
                    'model': 'deepseek-flash',
                    'input_tokens': 275245,
                    'output_tokens': 44907,
                    'cache_read_tokens': 15191680,
                    'reasoning_tokens': 54472,
                    'estimated_cost_usd': 0.1465,
                    'cost_known': true,
                    'turns': 9,
                    'tool_calls': 22,
                    'updated_at_ms': nowMs,
                    'file_path': '/home/sunny/.local/share/opencode/opencode.db',
                  },
                ],
              },
            };
          }
          if (b['action'] == 'local_agents_preview') {
            previewCalls.add(b);
            return {
              'local_agents_preview': [
                {'role': 'user', 'text': 'Check Linux opencode.db projects'},
                {'role': 'assistant', 'text': 'Loaded directly from Go SQLite.'},
              ],
            };
          }
        }
        return status;
      }

      tester.view.physicalSize = const Size(1240, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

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

      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-local-service-source')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-local-service-source')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('ai-overview-branch-main')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ai-overview-branch-main')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('ai-local-session-ses_linux_db')),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-local-session-preview-ses_linux_db')),
      );
      await tester.tap(
        find.byKey(const ValueKey('ai-local-session-preview-ses_linux_db')),
      );
      await tester.pumpAndSettle();
      expect(previewCalls.length, 1);
      expect(find.textContaining('Loaded directly from Go SQLite.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
