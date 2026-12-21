import 'dart:io';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/ai_workbench/ai_client_integrator.dart';
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_desktop/ui/ai_workbench/ai_workbench_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
        final integrator = AiClientIntegrator(homeDirectoryOverride: home);
        await tester.pumpWidget(
          MaterialApp(
            theme: ackwrapTheme(Brightness.dark),
            home: Scaffold(
              body: AiWorkbenchPage(
                call: call,
                clientIntegrator: integrator,
              ),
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
        expect(
          find.text(strings.aiTestDirectoryFailed('AI_MODELS_AUTH', 42)),
          findsOneWidget,
        );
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
            clientIntegrator: AiClientIntegrator(homeDirectoryOverride: home),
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
        final integrator = AiClientIntegrator(homeDirectoryOverride: home);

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
        expect(find.byKey(const ValueKey('ai-cli-restore-claude')), findsOneWidget);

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
        expect(find.byKey(const ValueKey('ai-cli-restore-claude')), findsNothing);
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
      final integrator = AiClientIntegrator(homeDirectoryOverride: home);

      final historyQueries = <Map<String, String>?>[];
      final now = DateTime.now();
      final today = now.toIso8601String().substring(0, 10);
      final resetFuture = now.millisecondsSinceEpoch ~/ 1000 + 7200;

      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        if (route == ManagementRoute.getAiHistory) {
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
              child: AiWorkbenchPage(
                call: call,
                clientIntegrator: integrator,
              ),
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
      await tester.enterText(find.byType(TextField).first, 'codex');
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
              child: AiWorkbenchPage(
                call: call,
                clientIntegrator: integrator,
              ),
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
      await tester.tap(find.byKey(const ValueKey('ai-picker-filter-reasoning')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-picker-model-p1-gpt-5')));
      await tester.pumpAndSettle();
      // Redacted preview dialog opens automatically; confirm apply
      await tester.tap(find.byKey(const ValueKey('ai-cli-quick-apply-btn')));
      await tester.pumpAndSettle();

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
      final integrator = AiClientIntegrator(homeDirectoryOverride: home);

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
              final b = Map<String, dynamic>.from(body['client_binding'] as Map);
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
              child: AiWorkbenchPage(
                call: call,
                clientIntegrator: integrator,
              ),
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
      expect(find.byKey(const ValueKey('ai-profile-card-prof-1')), findsOneWidget);

      // 2. Gateway settings tab: create named key and display one-time secret
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-tab-settings')),
      );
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
      expect(find.byKey(const ValueKey('ai-gateway-key-key-1')), findsOneWidget);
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
      final integrator = AiClientIntegrator(homeDirectoryOverride: home);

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
              child: AiWorkbenchPage(
                call: call,
                clientIntegrator: integrator,
              ),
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
      expect(find.byKey(const ValueKey('ai-route-topology-section')), findsOneWidget);
      expect(find.text(strings.aiRouteStateCooldown(35)), findsOneWidget);
      expect(find.text(strings.aiRouteStateResponding), findsOneWidget);
      expect(find.textContaining('attempt 1: Kimi/kimi-for-coding -> 429'), findsOneWidget);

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
      final integrator = AiClientIntegrator(homeDirectoryOverride: home);

      final now = DateTime.now();
      final today = now.toIso8601String().substring(0, 10);
      final reqTime = now.millisecondsSinceEpoch;

      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        if (route == ManagementRoute.getAiHistory) {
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
              {
                'key': 'claude-code',
                'count': 5,
                'failed': 1,
                'cost': 1.5,
              },
            ],
            'recent': [
              {
                'time': reqTime,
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
                'input_tokens': 1000,
                'output_tokens': 400,
                'cache_read_tokens': 1000,
                'cache_write_tokens': 200,
                'metered': true,
                'cost': 1.5,
                'priced': true,
                'attempts': 2,
                'failover_reason': 'rate_limited',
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
              child: AiWorkbenchPage(
                call: call,
                clientIntegrator: integrator,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Usage tab
      await tester.tap(find.byKey(const ValueKey('ai-tab-usage')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-budget-cache-card')), findsOneWidget);
      expect(find.text('50.0%'), findsOneWidget); // 1000 / (1000 + 1000) cache hit rate

      // Switch dimension to Client, then back to Model and drill down
      await tester.ensureVisible(
        find.byKey(const ValueKey('ai-usage-dim-client')),
      );
      await tester.tap(find.byKey(const ValueKey('ai-usage-dim-client')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-breakdown-row-client-claude-code')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('ai-usage-dim-model')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-breakdown-row-model-claude-sonnet-4-5')));
      await tester.pumpAndSettle();

      // Automatically switched to History tab with query prefilled
      final searchField = tester.widget<TextField>(
        find.byKey(const ValueKey('ai-history-search')),
      );
      expect(searchField.controller?.text, 'claude-sonnet-4-5');

      // Tap request row to open detail dialog with full decision steps
      await tester.tap(
        find.byKey(ValueKey('ai-request-row-$reqTime-claude-sonnet-4-5')),
      );
      await tester.pumpAndSettle();
      expect(find.text(strings.aiRequestDetailTitle), findsOneWidget);
      expect(find.textContaining('attempt 2: Anthropic/claude-sonnet-4-5 -> 200'), findsOneWidget);
      expect(find.text('DevKey'), findsWidgets);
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
      final integrator = AiClientIntegrator(homeDirectoryOverride: home);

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
              child: AiWorkbenchPage(
                call: call,
                clientIntegrator: integrator,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Add conditional routing rule in Routes tab
      await tester.tap(find.byKey(const ValueKey('ai-tab-routes')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('ai-cond-rule-add')));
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

      // 2. Configure privacy protection and test live local redaction preview
      await tester.ensureVisible(find.byKey(const ValueKey('ai-tab-settings')));
      await tester.tap(find.byKey(const ValueKey('ai-tab-settings')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('ai-privacy-enable')));
      await tester.tap(find.byKey(const ValueKey('ai-privacy-enable')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('ai-privacy-test-input')),
        'token sk-1234567890abcdef123456',
      );
      await tester.pumpAndSettle();
      expect(find.text('token [REDACTED:api_key]'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ai-privacy-save')));
      await tester.pumpAndSettle();
      expect(privacy['enabled'], isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
