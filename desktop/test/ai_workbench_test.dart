import 'package:ackwrap_desktop/ackwrap_api.dart';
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
        var starts = 0;
        var running = false;
        Future<Object?> call(ManagementRoute route, {Object? body}) async {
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

        await tester.pumpWidget(
          MaterialApp(
            theme: ackwrapTheme(Brightness.dark),
            home: Scaffold(body: AiWorkbenchPage(call: call)),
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
    await tester.pumpWidget(
      MaterialApp(
        theme: ackwrapTheme(Brightness.light),
        home: Scaffold(
          body: AiWorkbenchPage(
            call: (route, {body}) async => {'available': false},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(strings.aiUnavailable), findsOneWidget);
    expect(find.text(strings.aiStart), findsNothing);
  });
}
