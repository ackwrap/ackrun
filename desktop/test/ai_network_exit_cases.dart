part of 'ai_workbench_test.dart';

void _networkExitTests() {
  for (final width in [380.0, 1100.0]) {
    testWidgets(
      'Network exit requires Mixed and supports live provider overrides at $width',
      (tester) async {
        final locale = desktopLocale;
        initializeDesktopLanguage([Locale(width < 500 ? 'zh' : 'en')]);
        addTearDown(() => initializeDesktopLanguage([locale]));
        await tester.binding.setSurfaceSize(Size(width, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final home = Directory.systemTemp.createTempSync();
        addTearDown(() => home.deleteSync(recursive: true));
        final state = _state({});
        final provider = state['workspace']['providers'][0] as Map;
        final settings = state['workspace']['settings'] as Map;
        var enabled = false, running = true, reject = false;
        var probes = 0;
        final events = StreamController<RealtimeEvent>.broadcast();
        addTearDown(events.close);
        final updates = <Map>[];
        Future<Object?> call(
          ManagementRoute route, {
          Object? body,
          Map<String, String>? query,
        }) async {
          if (route == ManagementRoute.postAiPreview) {
            if ((body as Map)['action'] == 'network_probe') {
              probes++;
              expect(body['id'], probes > 2 ? 'p' : null);
              if (probes == 1) {
                return {'ok': false, 'code': 'AI_NETWORK_CERTIFICATE'};
              }
              return {
                'ok': true,
                'ip': '192.0.2.17',
                'latency_ms': 35,
                'network': {
                  'mode': 'mixed',
                  'actual': 'direct',
                  'connect_ms': 10,
                },
              };
            }
            expect(body['action'], 'network_options');
            return {
              'running': running,
              'mixed': enabled && running,
              if (running) 'groups': ['proxy', 'Strategy'],
              if (running)
                'nodes': [
                  {'uid': 'a', 'name': 'Alpha', 'type': 'http'},
                  {'uid': 'b', 'name': 'Beta', 'type': 'socks'},
                ],
            };
          }
          if (route == ManagementRoute.postAiTestProvider) {
            return {
              'ok': true,
              'model_count': 2,
              'latency_ms': 17,
              'network': {
                'mode': 'mixed',
                'actual': 'node',
                'node': 'Alpha',
                'connect_ms': 1,
                'reused': true,
              },
            };
          }
          if (route == ManagementRoute.postAiWorkspace) {
            final change = body as Map;
            expect(change['action'], 'network_exit');
            if (reject) {
              reject = false;
              enabled = false;
              throw const ApiException('', code: 'AI_MIXED_REQUIRED');
            }
            updates.add(change);
            final target = change['id'] == 'p' ? provider : settings;
            final next = change['network_exit'] as Map;
            if (next['mode'] == 'inherit') {
              target.remove('network_exit');
            } else {
              target['network_exit'] = next;
            }
          }
          if (route == ManagementRoute.getAiHistory ||
              route == ManagementRoute.postAiHistory) {
            return {'days': [], 'recent': []};
          }
          return state;
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: ackwrapTheme(Brightness.dark),
            home: Scaffold(
              body: AckwrapToastHost(
                child: AiWorkbenchPage(
                  call: call,
                  realtimeEvents: events.stream,
                  clientIntegrator: AiClientIntegrator(
                    homeDirectoryOverride: home,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Finder keyed(String id) => find.byKey(ValueKey(id));
        Future<void> tap(String key) async {
          final f = keyed(key);
          expect(f, findsOneWidget, reason: key);
          await tester.ensureVisible(f);
          await tester.pumpAndSettle();
          await tester.tap(f);
          await tester.pumpAndSettle();
        }

        await _openAiTab(tester, 'settings');
        expect(probes, 0);
        await tap('ai-probe-default');
        expect(find.text(strings.aiExitCertificate), findsOneWidget);
        await tap('ai-probe-default');
        expect(find.textContaining('192.0.2.17'), findsOneWidget);
        expect(find.text(strings.aiExitCertificate), findsNothing);
        await tap('ai-network-exit');
        expect(
          tester.widget<AckwrapChoice>(keyed('ai-exit-mixed')).onPressed,
          isNull,
        );
        expect(find.text(strings.aiExitMixedRequired), findsOneWidget);
        await tap('ai-exit-node');
        await tester.enterText(keyed('ai-exit-search'), 'beta');
        await tester.pumpAndSettle();
        expect(keyed('ai-exit-target-a'), findsNothing);
        await tap('ai-exit-target-b');
        await tap('ai-exit-save');
        expect(updates.single.containsKey('id'), false);
        expect(updates.single['network_exit']['node_uid'], 'b');
        expect(find.textContaining('192.0.2.17'), findsNothing);

        enabled = true;
        await tap('ai-network-exit');
        await tap('ai-exit-mixed');
        reject = true;
        await tap('ai-exit-save');
        expect(updates.length, 1);
        expect(
          tester.widget<FilledButton>(keyed('ai-exit-save')).onPressed,
          isNull,
        );
        enabled = true;
        await tap('ai-exit-refresh');
        await tap('ai-exit-save');
        expect(settings['network_exit']['mode'], 'mixed');

        await _openAiTab(tester, 'providers');
        await tap('ai-probe-p');
        await tap('ai-provider-test-p');
        expect(find.textContaining(strings.aiExitReused), findsOneWidget);
        expect(find.textContaining('192.0.2.17'), findsOneWidget);
        events.add(const RealtimeEvent(type: 'local.proxy.changed'));
        await tester.pumpAndSettle();
        expect(find.textContaining(strings.aiExitReused), findsNothing);
        expect(find.textContaining('192.0.2.17'), findsNothing);
        await tap('ai-provider-test-p');
        await tap('ai-provider-exit-p');
        await tap('ai-exit-group');
        await tap('ai-exit-target-proxy');
        await tap('ai-exit-save');
        expect(updates.last['id'], 'p');
        expect(provider['network_exit']['group'], 'proxy');
        expect(find.textContaining(strings.aiExitReused), findsNothing);
        await tap('ai-provider-exit-p');
        await tap('ai-exit-inherit');
        await tap('ai-exit-save');
        expect(provider.containsKey('network_exit'), false);
        expect(settings['network_exit']['mode'], 'mixed');

        running = false;
        await _openAiTab(tester, 'settings');
        await tap('ai-network-exit');
        expect(
          tester.widget<AckwrapChoice>(keyed('ai-exit-node')).onPressed,
          isNull,
        );
        expect(find.text(strings.aiExitStopped), findsOneWidget);
        await tap('ai-exit-direct');
        await tester.tap(find.text(strings.cancel).last);
        await tester.pumpAndSettle();
        expect(settings['network_exit']['mode'], 'mixed');
        expect(tester.takeException(), isNull);
      },
    );
  }
}
