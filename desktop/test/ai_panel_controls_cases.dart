part of 'ai_workbench_test.dart';

class PanelFixture extends AiClientIntegrator {
  const PanelFixture({this.installed, this.grok = false});
  final bool grok;

  @override
  Future<(List<AiClientStatus>, GrokDefaults?)> inspectWorkbench({
    int? gatewayPort,
    required bool native,
  }) async => (
    await inspectAll(gatewayPort: gatewayPort),
    native && grok ? (model: 'grok-4.7', effort: 'high') : null,
  );
  final Set<AiCliClient>? installed;

  @override
  bool? matchesManagedFiles(AiCliClient client) => null;

  @override
  Future<List<AiClientStatus>> inspectAll({int? gatewayPort}) async => [
    for (final client in AiCliClient.values)
      AiClientStatus(
        client: client,
        installed: installed?.contains(client) ?? true,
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
  testWidgets('Overview refresh rescans clients without a gateway', (
    tester,
  ) async {
    final installed = {AiCliClient.antigravity};
    await tester.pumpWidget(
      MaterialApp(
        theme: ackwrapTheme(Brightness.light),
        home: Scaffold(
          body: AiWorkbenchPage(
            call: null,
            clientIntegrator: PanelFixture(installed: installed),
            localReport: AiLocalReport(null),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Finder row(String id) => find.byKey(ValueKey('ai-overview-model-$id'));
    expect(row('agy'), findsOneWidget);
    expect(row('codex'), findsNothing);
    expect(row('opencode'), findsNothing);
    installed.addAll([AiCliClient.codex, AiCliClient.openCode]);
    final refresh = find.byKey(const ValueKey('ai-refresh-btn'));
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(row('codex'), findsOneWidget);
    expect(row('opencode'), findsOneWidget);
    expect(row('agy'), findsOneWidget);
    installed.remove(AiCliClient.codex);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(row('codex'), findsNothing);
    expect(row('opencode'), findsOneWidget);
  });

  for (final glass in [false, true]) {
    testWidgets('Workbench folds overflow tabs on one row, glass=$glass', (
      tester,
    ) async {
      final old = desktopLocale;
      initializeDesktopLanguage([const Locale('zh')]);
      addTearDown(() => initializeDesktopLanguage([old]));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(950, 800));
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.light, glass: glass),
          home: const Scaffold(
            body: AiWorkbenchPage(
              call: panelCall,
              clientIntegrator: PanelFixture(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Finder keyed(String name) => find.byKey(ValueKey('ai-$name'));
      final summary = keyed('overview-local-agents');
      expect(
        find.descendant(of: summary, matching: find.byType(AckwrapGlass)),
        glass ? findsOneWidget : findsNothing,
      );
      final menu = keyed('nav-menu');
      final refresh = keyed('refresh-btn');
      final initial = tester.getCenter(refresh);
      expect(tester.getRect(menu).right, lessThan(tester.getRect(refresh).left));
      final tabs = find.byWidgetPredicate(
        (w) => w is AckwrapChoice && w.tab,
      );
      final visible = tabs.evaluate().length;
      expect(visible, inInclusiveRange(2, 11));
      for (var i = 0; i < visible; i++) {
        expect(tester.getCenter(tabs.at(i)).dy, closeTo(initial.dy, 1));
        final label = find.descendant(
          of: tabs.at(i),
          matching: find.byType(Text),
        );
        expect(tester.getSize(label).height, lessThan(24));
      }
      await tester.tap(menu);
      await tester.pumpAndSettle();
      expect(keyed('nav-menu-overview'), findsNothing);
      expect(find.bySubtype<PopupMenuItem>(), findsNWidgets(12 - visible));
      await tester.tap(keyed('nav-menu-settings'));
      await tester.pumpAndSettle();
      final settings = keyed('tab-settings');
      expect(tester.widget<AckwrapChoice>(settings).selected, isTrue);
      expect(tester.getCenter(refresh), initial);
      await tester.binding.setSurfaceSize(const Size(2200, 800));
      await tester.pumpAndSettle();
      expect(menu, findsNothing);
      expect(tester.widget<AckwrapChoice>(settings).selected, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'Only detected clients are listed and eligible models are synced once',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 950));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final probes = <Object?>[];
      var writes = 0;
      Future<Object?> call(
        ManagementRoute route, {
        Object? body,
        Map<String, String>? query,
      }) async {
        if (route == ManagementRoute.postAiWorkspace) writes++;
        if (route == ManagementRoute.postAiTestProvider) {
          probes.add(body);
          return {
            'ok': true,
            'model_count': 1,
            'latency_ms': 5,
            'models': ['manual', 'detected-model'],
          };
        }
        final result = await panelCall(route, body: body, query: query) as Map;
        if (result['workspace'] case final Map workspace) {
          workspace['providers'] = [
            for (final id in ['valid', 'expired'])
              {
                'id': id,
                'name': id,
                'base_url': 'https://fixture.invalid/v1',
                'protocol': 'openai',
                'enabled': true,
                'has_key': true,
                'models': ['manual'],
                if (id == 'expired')
                  'accounts': [
                    {
                      'id': 'a',
                      'name': 'fixture',
                      'enabled': true,
                      'kind': 'cli_codex',
                      'expires_at': 1,
                    },
                  ],
              },
          ];
        }
        return result;
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AiWorkbenchPage(
              call: call,
              clientIntegrator: const PanelFixture(
                installed: {AiCliClient.antigravity},
                grok: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Finder keyed(String name) => find.byKey(ValueKey('ai-$name'));
      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      for (final c in AiCliClient.values) {
        expect(
          keyed('overview-model-${c.id}'),
          c == AiCliClient.antigravity ? findsOneWidget : findsNothing,
        );
      }
      expect(find.text('Grok Build'), findsOneWidget);
      expect(find.text(strings.aiGrokLocal), findsOneWidget);
      expect(probes, [
        {'id': 'valid', 'sync_models': true},
      ]);
      await _openAiTab(tester, 'clients');
      expect(keyed('cli-switch-agy'), findsOneWidget);
      expect(find.text('Grok Build'), findsOneWidget);
      expect(keyed('cli-switch-grok'), findsNothing);
      expect(keyed('cli-switch-codex'), findsNothing);
      await _openAiTab(tester, 'providers');
      expect(find.text('detected-model'), findsOneWidget);
      expect(find.text(strings.aiDirectoryExpired), findsOneWidget);
      expect(probes, hasLength(1));
      await tap(find.text(strings.aiProviderAdd));
      expect(keyed('editor-exit'), findsOneWidget);
      expect(keyed('exit-save'), findsNothing);
      await tap(keyed('exit-direct'));
      expect(
        tester.widget<AckwrapChoice>(keyed('exit-direct')).selected,
        isTrue,
      );
      expect(
        tester.widget<AckwrapChoice>(keyed('exit-mixed')).onPressed,
        isNull,
      );
      expect(writes, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('AI controls use the common switch, action, selector and dialog', () {
    final rawControl = RegExp(
      r'\b(?:Switch(?:ListTile)?|CupertinoSwitch|ChoiceChip|FilterChip|DropdownButton(?:FormField)?|DropdownMenu|showDialog|AckwrapActionButton)(?:\.adaptive)?(?:<[^\n(]+>)?\s*\(',
    );
    final files = Directory('lib/ui/ai_workbench').listSync().whereType<File>();
    for (final file in files.where((f) => f.path.endsWith('.dart'))) {
      final source = file.readAsStringSync();
      final usages = rawControl.allMatches(source).map((m) => m[0]).toList();
      if (file.path.endsWith('ai_workbench_page.dart')) {
        expect(
          usages,
          unorderedEquals([
            'Switch(',
            'AckwrapActionButton(',
            'showDialog<T>(',
          ]),
        );
      } else {
        expect(usages, isEmpty, reason: file.path);
      }
    }
  });

  for (final width in [380.0, 920.0, 1700.0, 1920.0, 2560.0]) {
    testWidgets('Workbench controls align and keep committed values at $width', (
      tester,
    ) async {
      final old = desktopLocale;
      initializeDesktopLanguage([Locale(width == 920 ? 'en' : 'zh')]);
      addTearDown(() => initializeDesktopLanguage([old]));
      await tester.binding.setSurfaceSize(Size(width, 940));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(
            width == 920 ? Brightness.light : Brightness.dark,
            density: switch (width) {
              1920 => AckwrapDensity.standard,
              2560 => AckwrapDensity.comfortable,
              _ => AckwrapDensity.compact,
            },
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

      await _openAiTab(tester, 'clients');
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
        if (width == 1700 || width == 2560) sameLine(claudeModel, slotBox);
      }
      for (final action in ['config', 'guide', 'folder']) {
        final codex = button(keyed('cli-$action-codex'));
        final claude = button(keyed('cli-$action-claude'));
        expect(codex.height, modelBox.height);
        if (width == 1700) expect(claude.left, closeTo(codex.left, .1));
        if (width >= 1920) {
          expect(claudeModel.left, greaterThan(modelBox.right));
          expect(
            claude.left - claudeModel.left,
            closeTo(codex.left - modelBox.left, .1),
          );
        }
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

      Size transformedSize(Finder control) => Rect.fromPoints(
        tester.getTopLeft(control),
        tester.getBottomRight(control),
      ).size;
      final clientSize = transformedSize(keyed('cli-switch-codex'));
      await tap('cli-switch-codex');
      await tester.tap(find.text(strings.aiCancel).last);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(keyed('cli-switch-codex')).value, isFalse);
      await _openAiTab(tester, 'resources');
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
      await _openAiTab(tester, 'settings');
      double? switchRight;
      for (final name in [
        'alert-budget',
        'alert-quota',
        'alert-system',
        'warmup-enable',
        'privacy-enable',
      ]) {
        final row = keyed(name);
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        final control = find.descendant(of: row, matching: find.byType(Switch));
        final bounds = Rect.fromPoints(
          tester.getTopLeft(control),
          tester.getBottomRight(control),
        );
        // Includes the switch's internal padding. The full row stays clickable.
        expect(bounds.width, closeTo(clientSize.width, .1));
        expect(bounds.height, closeTo(clientSize.height, .1));
        expect(bounds.width, lessThanOrEqualTo(46));
        expect(bounds.height, lessThanOrEqualTo(31));
        final card = find.ancestor(of: row, matching: find.byType(Card)).first;
        final contentRight = tester.getTopRight(card).dx - 16;
        expect(tester.getTopRight(row).dx, closeTo(contentRight, .1));
        expect(bounds.right, closeTo(contentRight, .1));
        switchRight ??= bounds.right;
        expect(bounds.right, closeTo(switchRight, .1));
        expect(tester.getCenter(row).dy, closeTo(bounds.center.dy, .1));
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
