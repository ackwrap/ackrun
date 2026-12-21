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
        Future<Object?> call(ManagementRoute route, {Object? body}) async {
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
            call: (route, {body}) async => {'available': false},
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
        Future<Object?> call(ManagementRoute route, {Object? body}) async {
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
}
