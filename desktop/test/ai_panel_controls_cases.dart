part of 'ai_workbench_test.dart';

class PanelFixture extends AiClientIntegrator {
  const PanelFixture();

  @override
  bool? matchesManagedFiles(AiCliClient client) => null;

  @override
  Future<List<AiClientStatus>> inspectAll({int? gatewayPort}) async => [
    for (final client in AiCliClient.values)
      AiClientStatus(
        client: client,
        configPath: 'workspace/${client.id}/config',
        configExists: true,
        parseError: false,
        hasOfficialOAuth: client == AiCliClient.codex,
        detectedMode: switch (client) {
          AiCliClient.codex => AiClientDetectedMode.official,
          AiCliClient.claudeCode => AiClientDetectedMode.direct,
          _ => AiClientDetectedMode.unconfigured,
        },
        activeBaseUrl: '',
        activeModel: switch (client) {
          AiCliClient.codex => 'gpt-5',
          AiCliClient.openCode => 'example/reasoning-model-with-a-long-name',
          _ => '',
        },
        managedByAckwrap: false,
        hasBackup: false,
        hasLegacyConfig: false,
        reasoningEffort: client == AiCliClient.codex ? 'medium' : '',
        slotModels: client == AiCliClient.claudeCode
            ? const {
                'opus': 'claude-opus',
                'sonnet': 'claude-sonnet',
                'haiku': 'claude-haiku',
              }
            : const {},
      ),
  ];
}

Future<Object?> panelCall(
  ManagementRoute route, {
  Object? body,
  Map<String, String>? query,
}) async {
  if (route == ManagementRoute.postAiPreview) {
    return {'resources': []};
  }
  if (route == ManagementRoute.getAiHistory ||
      route == ManagementRoute.postAiHistory) {
    return {'days': [], 'recent': []};
  }
  return {
    'available': true,
    'running': false,
    'workspace': {
      'providers': [],
      'routes': [],
      'settings': {
        'projects': [
          {
            'id': 'p',
            'name': 'Example',
            'environment': 'native',
            'client': 'codex',
            'directory': 'workspace/example',
          },
        ],
      },
    },
  };
}

void _panelControlsTests() {
  for (final width in [380.0, 920.0, 1700.0]) {
    testWidgets(
      'Workbench controls align and keep committed values at $width',
      (tester) async {
        final old = desktopLocale;
        initializeDesktopLanguage([Locale(width == 920 ? 'en' : 'zh')]);
        addTearDown(() => initializeDesktopLanguage([old]));
        await tester.binding.setSurfaceSize(Size(width, 940));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(
            theme: ackwrapTheme(
              width == 920 ? Brightness.light : Brightness.dark,
            ),
            home: Scaffold(
              body: AiWorkbenchPage(
                call: panelCall,
                clientIntegrator: const PanelFixture(),
                onOpenMcpSettings: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        Finder keyed(String name) => find.byKey(ValueKey('ai-$name'));
        Future<void> tap(String name) async {
          final f = keyed(name);
          await tester.ensureVisible(f);
          await tester.pumpAndSettle();
          await tester.tap(f);
          await tester.pumpAndSettle();
        }

        for (final column in ['model', if (width > 680) 'effort']) {
          final start = tester.getTopLeft(keyed('overview-$column-codex')).dx;
          for (final client in AiCliClient.values) {
            final cell = keyed('overview-$column-${client.id}');
            expect(tester.getTopLeft(cell).dx, closeTo(start, .1));
          }
        }

        await tap('tab-clients');
        final picker = keyed('cli-quick-model-codex');
        final effort = keyed('cli-effort-codex');
        // The form field can reserve extra space below the painted fill.
        // Measure the decorated box, not the outer form widget.
        Rect paintedField(Finder parent, Finder contents) {
          final child = find.descendant(of: parent, matching: contents).first;
          final box = InputDecorator.containerOf(tester.element(child))!;
          return box.localToGlobal(Offset.zero) & box.size;
        }

        Rect selector(Finder f) => paintedField(f, find.byType(Row));
        Rect button(Finder f) => tester.getRect(
          find.descendant(of: f, matching: find.byType(Material)).first,
        );

        void sameLine(Rect first, Rect other) {
          expect(first.top, closeTo(other.top, .1));
          expect(first.bottom, closeTo(other.bottom, .1));
        }

        await tester.ensureVisible(picker);
        await tester.pumpAndSettle();
        final modelBox = button(picker);
        expect(selector(effort).height, modelBox.height);
        if (width > 680) sameLine(modelBox, selector(effort));
        final claudeModel = button(keyed('cli-quick-model-claude'));
        final claudeEffort = selector(keyed('cli-effort-claude'));
        expect(claudeEffort.height, claudeModel.height);
        if (width > 680) sameLine(claudeModel, claudeEffort);
        for (final slot in ['opus', 'sonnet', 'haiku']) {
          final slotBox = button(keyed('cli-claude-slot-$slot'));
          expect(slotBox.height, claudeModel.height);
          if (width > 1200) sameLine(claudeModel, slotBox);
        }
        for (final action in ['config', 'guide', 'folder']) {
          final codex = button(keyed('cli-$action-codex'));
          final claude = button(keyed('cli-$action-claude'));
          expect(codex.height, modelBox.height);
          if (width > 1200) expect(claude.left, closeTo(codex.left, .1));
        }
        await tap('cli-effort-codex');
        await tester.tap(find.text(strings.aiCliEffortHigh).last);
        await tester.pumpAndSettle();
        await tester.tap(find.text(strings.aiCancel).last);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: effort,
            matching: find.text(strings.aiCliEffortMedium),
          ),
          findsOneWidget,
        );

        await tap('cli-switch-codex');
        await tester.tap(find.text(strings.aiCancel).last);
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(keyed('cli-switch-codex')).value, isFalse);
        await tap('tab-resources');
        final scope = keyed('resource-scope-');
        final dropdown = selector(scope);
        final search = paintedField(
          keyed('resource-search-0'),
          find.byType(EditableText),
        );
        expect(dropdown.height, modelBox.height);
        expect(search.height, modelBox.height);
        if (width > 680) sameLine(dropdown, search);
        await tap('resource-scope-');
        await tester.tap(find.text('Example · codex').last);
        await tester.pumpAndSettle();
        expect(keyed('resource-scope-p'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
