import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('table selection and row buttons keep their target geometry', (
    tester,
  ) async {
    for (final density in [
      AckwrapDensity.compact,
      AckwrapDensity.mobile,
      AckwrapDensity.touch,
    ]) {
      final theme = ackwrapTheme(Brightness.dark, density: density);
      final tokens = theme.extension<AckwrapTokens>()!;
      bool? changed;
      var hits = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Column(
              children: [
                AckwrapTableCheckbox(
                  label: 'Current page',
                  value: null,
                  caption: true,
                  density: AckwrapCheckboxDensity.compact,
                  onChanged: (value) => changed = value,
                ),
                AckwrapActionButton(
                  size: AckwrapButtonSize.row,
                  icon: Icons.route,
                  label: 'Long label',
                  tooltip: 'Full title',
                  style: ButtonStyle(
                    fixedSize: WidgetStatePropertyAll(
                      Size(72, tokens.controlHeight(28)),
                    ),
                  ),
                  onPressed: () => hits++,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isNull);
      expect(
        tester.getSize(find.byType(Checkbox)).width,
        tokens.controlHeight(16),
      );
      await tester.tap(find.text('Current page'));
      expect(changed, isTrue);
      final row = find.byType(OutlinedButton);
      expect(tester.getSize(row), Size(72, tokens.controlHeight(28)));
      expect(
        tester.widget<Text>(find.text('Long label')).overflow,
        TextOverflow.ellipsis,
      );
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(hits, 1);
      expect(tester.widget<OutlinedButton>(row).focusNode!.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('panel padding includes its border only on solid surfaces', (
    tester,
  ) async {
    for (final glass in [false, true]) {
      final theme = ackwrapTheme(Brightness.light, glass: glass);
      const inside = ValueKey('inside');
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: const Scaffold(
            body: AckwrapCard.panel(
              padding: EdgeInsets.all(12),
              child: AckwrapInsetPanel(
                child: SizedBox(key: inside, width: 100, height: 30),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final origin = tester.getTopLeft(find.byType(AckwrapCard));
      final inset = glass ? 25.0 : 26.0;
      expect(
        tester.getTopLeft(find.byKey(inside)) - origin,
        Offset(inset, inset),
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('Windows glass dashboard shares the tab strip lens and ink', (
    tester,
  ) async {
    const options = {'both': 'TUN + Mixed', 'tun': 'TUN', 'mixed': 'Mixed'};
    final lens = find.byKey(const ValueKey('glass-indicator'));
    final writes = <String>[];
    for (final brightness in Brightness.values) {
      final theme = ackwrapTheme(
        brightness,
        glass: true,
        platform: TargetPlatform.windows,
      );
      final t = theme.extension<AckwrapTokens>()!;
      Future<void> show(
        String value, {
        double width = 290,
        bool locked = false,
        bool contrast = false,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: MediaQuery(
              data: MediaQueryData(highContrast: contrast),
              child: Center(
                child: SizedBox(
                  width: width,
                  child: AckwrapModeGroup(
                    options: options,
                    value: value,
                    outlinedPill: true,
                    onChanged: locked ? null : writes.add,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      BoxDecoration thumb() =>
          tester.widget<DecoratedBox>(lens).decoration as BoxDecoration;
      TextButton button(String label) =>
          tester.widget<TextButton>(find.widgetWithText(TextButton, label));

      await show('both');
      final start = tester.getRect(lens);
      expect(thumb().border, isNull);
      expect(thumb().gradient, isNull);
      expect(
        thumb().color,
        t.dark ? const Color(0x556e8bae) : const Color(0xf7ffffff),
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).color ==
                  t.text.withValues(alpha: t.dark ? .12 : .075),
        ),
        findsOneWidget,
      );
      final ink = button(
        'TUN + Mixed',
      ).style!.foregroundColor!.resolve({WidgetState.disabled})!;
      expect(ink, t.accent);
      writes.clear();
      await tester.tap(find.text('Mixed'));
      expect(writes, ['mixed']);
      await show('mixed', locked: true);
      expect(
        tester.getRect(lens).left,
        closeTo(start.left + 2 * start.width, .01),
      );
      expect(thumb().border, isNull);
      expect(button('TUN').onPressed, isNull);
      expect(
        button('Mixed').style!.foregroundColor!.resolve({WidgetState.disabled}),
        ink,
      );
      await show('mixed', contrast: true);
      expect(thumb().gradient, isNull);
      expect(thumb().color, t.card);
      expect(thumb().border, Border.all(color: t.accent));
      await show('mixed', width: 160);
      expect(lens, findsNothing);
      expect(
        button('Mixed').style!.backgroundColor!.resolve({WidgetState.disabled}),
        t.card,
      );
    }
  });

  testWidgets(
    'glass thumb retargets in flight and snaps with motion disabled',
    (tester) async {
      final theme = ackwrapTheme(Brightness.light, glass: true);
      Future<void> select(int selected, {bool still = false}) =>
          tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: MediaQuery(
                data: MediaQueryData(disableAnimations: still),
                child: Center(
                  child: SizedBox(
                    width: 300,
                    height: 44,
                    child: AckwrapLiquidIndicator(selected: selected, count: 3),
                  ),
                ),
              ),
            ),
          );
      final thumb = find.byKey(const ValueKey('glass-indicator'));
      await select(0);
      final start = tester.getRect(thumb);
      await select(2);
      await tester.pump(const Duration(milliseconds: 120));
      final mid = tester.getRect(thumb);
      expect(mid.width, greaterThan(start.width));
      await select(0);
      expect(tester.getRect(thumb), mid);
      await tester.pumpAndSettle();
      expect(tester.getRect(thumb), start);
      await select(2, still: true);
      expect(tester.getRect(thumb), start.shift(const Offset(200, 0)));
    },
  );

  testWidgets(
    'glass card uses one scoped blur and no filter in high contrast',
    (tester) async {
      for (final contrast in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ackwrapTheme(Brightness.dark, glass: true),
            home: MediaQuery(
              data: MediaQueryData(highContrast: contrast),
              child: const AckwrapCard(child: Text('Card')),
            ),
          ),
        );
        final blur = tester.widget<BackdropFilter>(find.byType(BackdropFilter));
        expect(blur.enabled, !contrast);
        expect(find.text('Card'), findsOneWidget);
      }
    },
  );

  testWidgets('glass navigation respects high contrast in both palettes', (
    tester,
  ) async {
    for (final brightness in Brightness.values) {
      final themes = AckwrapThemes(density: AckwrapDensity.mobile);
      final glass = themes.resolve(AckwrapAppearance.glass, brightness);
      final t = glass.extension<AckwrapTokens>()!;
      expect(t.copyWith().glass, isTrue);
      expect(t.brightness, brightness);
      expect(t.mobile, isTrue);
      expect(
        themes
            .resolve(AckwrapAppearance.light, brightness)
            .extension<AckwrapTokens>()!
            .glass,
        isFalse,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: glass,
          home: const MediaQuery(
            data: MediaQueryData(highContrast: true),
            child: AckwrapGlass(child: Text('Navigation')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<BackdropFilter>(find.byType(BackdropFilter)).enabled,
        isFalse,
      );
    }
  });

  for (final density in AckwrapDensity.values) {
    testWidgets('short select fits its options at $density', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark, density: density),
          home: Scaffold(
            body: SizedBox(
              width: 180,
              child: AckwrapSelect<int>(
                value: 1,
                items: [
                  for (var i = 0; i < 3; i++)
                    DropdownMenuItem(value: i, child: Text('Option $i')),
                ],
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(InputDecorator));
      await tester.pumpAndSettle();
      final options = find.byType(MenuItemButton);
      expect(options, findsNWidgets(3));
      final scroll = find
          .ancestor(of: options.first, matching: find.byType(Scrollable))
          .first;
      final menu = tester.getRect(
        find.ancestor(of: scroll, matching: find.byType(Material)).first,
      );
      expect(menu.width, closeTo(180, 1));
      expect(
        menu.bottom - tester.getRect(options.last).bottom,
        inInclusiveRange(0, 8),
      );
      await tester.tap(options.last);
      await tester.pumpAndSettle();
      expect(options, findsNothing);
    });
  }

  testWidgets('select stays below the field with a scrollable list', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(420, 360);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final field = find.byType(InputDecorator);
    final form = GlobalKey<FormState>();
    int? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: ackwrapTheme(Brightness.dark),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              children: [
                const SizedBox(height: 305),
                Form(
                  key: form,
                  child: AckwrapSelect<int>(
                    value: 6,
                    helperText: 'Help text',
                    onChanged: (value) => selected = value,
                    items: [
                      for (var i = 0; i < 18; i++)
                        DropdownMenuItem(value: i, child: Text('Option $i')),
                    ],
                  ),
                ),
                const SizedBox(height: 260),
              ],
            ),
          ),
        ),
      ),
    );
    final before = tester.getRect(field);
    await tester.tapAt(before.topLeft + const Offset(15, 15));
    await tester.pumpAndSettle();
    final options = find.byType(MenuItemButton);
    expect(options, findsNWidgets(18));
    final scroll = find
        .ancestor(of: options.first, matching: find.byType(Scrollable))
        .first;
    final menu = tester.getRect(scroll);
    final moved = tester.getRect(field);
    expect(moved.top, lessThan(before.top));
    expect(menu.top, greaterThan(moved.top + 34));
    expect(menu.top, lessThan(moved.bottom + 4));
    expect(menu.left, closeTo(moved.left, 1));
    expect(menu.width, closeTo(moved.width, 1));
    expect(menu.bottom, lessThanOrEqualTo(360));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(selected, 5);
    expect(options, findsNothing);

    form.currentState!.reset();
    await tester.pumpAndSettle();
    expect(selected, 6);
    expect(find.text('Option 6'), findsOneWidget);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      '$brightness controls match measured WebUI geometry and states',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ackwrapTheme(brightness),
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const TextField(key: ValueKey('text')),
                    AckwrapSelect<String>(
                      fieldKey: const ValueKey('select'),
                      value: 'value',
                      items: const [
                        DropdownMenuItem(value: 'value', child: Text('值')),
                      ],
                      onChanged: (_) {},
                    ),
                    FilledButton(onPressed: () {}, child: const Text('主按钮')),
                    OutlinedButton(onPressed: () {}, child: const Text('次按钮')),
                    OutlinedButton(
                      style: ackwrapButtonStyle(
                        context,
                        size: AckwrapButtonSize.row,
                      ),
                      onPressed: null,
                      child: const Text('表格操作'),
                    ),
                    AckwrapChoice(
                      label: '已选',
                      selected: true,
                      onPressed: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        for (final field in ['text', 'select']) {
          final frame = find.descendant(
            of: find.byKey(ValueKey(field)),
            matching: find.byType(InputDecorator),
          );
          expect(tester.getSize(frame).height, closeTo(34, .5));
        }
        expect(
          tester.getSize(find.widgetWithText(FilledButton, '主按钮')).height,
          32,
        );
        expect(
          tester.getSize(find.widgetWithText(OutlinedButton, '次按钮')).height,
          32,
        );
        expect(
          tester.getSize(find.widgetWithText(OutlinedButton, '表格操作')).height,
          28,
        );
        expect(
          tester.getSize(find.widgetWithText(TextButton, '已选')).height,
          28,
        );

        final theme = Theme.of(tester.element(find.byType(TextField)));
        final primary = theme.filledButtonTheme.style!;
        expect(
          primary.backgroundColor?.resolve({}),
          brightness == Brightness.dark
              ? const Color(0xffff913f)
              : const Color(0xffe9a46d),
        );
        expect(
          primary.backgroundColor?.resolve({WidgetState.hovered}),
          isNot(primary.backgroundColor?.resolve({})),
        );
        expect(
          primary.backgroundColor?.resolve({WidgetState.disabled}),
          isNot(primary.backgroundColor?.resolve({})),
        );
        expect(
          primary.side?.resolve({WidgetState.focused})?.color,
          theme.colorScheme.primary,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('the same controls use touch targets on a phone-size viewport', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(390, 740);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    var selected = 'a';
    var checked = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: ackwrapTheme(
          Brightness.light,
          density: AckwrapDensity.touch,
          platform: TargetPlatform.android,
        ),
        home: Scaffold(
          body: Column(
            children: [
              const TextField(key: ValueKey('touch-input')),
              AckwrapSelect<String>(
                fieldKey: const ValueKey('touch-select'),
                value: selected,
                items: const [
                  DropdownMenuItem(value: 'a', child: Text('第一项')),
                  DropdownMenuItem(value: 'b', child: Text('第二项')),
                ],
                onChanged: (value) => selected = value!,
              ),
              AckwrapChoice(label: '筛选', selected: true, onPressed: () {}),
              AckwrapIconAction(
                label: '刷新',
                icon: Icons.refresh,
                onPressed: () {},
              ),
              AckwrapActionButton(
                label: '查看',
                icon: Icons.visibility_outlined,
                size: AckwrapButtonSize.row,
                onPressed: () {},
              ),
              AckwrapActionButton(
                label: '跟随',
                size: AckwrapButtonSize.toolbar,
                onPressed: () {},
              ),
              AckwrapCheckbox(
                label: '启用规则',
                inline: true,
                value: false,
                onChanged: (value) => checked = value,
              ),
              AckwrapNavigationItem(
                key: const ValueKey('touch-navigation'),
                label: '节点管理',
                icon: Icons.hub_outlined,
                selected: true,
                onPressed: () {},
              ),
              FilledButton(onPressed: () {}, child: const Text('保存')),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final target in [
      find.byKey(const ValueKey('touch-input')),
      find.byKey(const ValueKey('touch-select')),
      find.widgetWithText(TextButton, '筛选'),
      find.byTooltip('刷新'),
      find.widgetWithText(OutlinedButton, '查看'),
      find.widgetWithText(OutlinedButton, '跟随'),
      find.byType(Checkbox),
      find.byKey(const ValueKey('touch-navigation')),
      find.widgetWithText(FilledButton, '保存'),
    ]) {
      expect(tester.getSize(target).height, greaterThanOrEqualTo(48));
    }
    expect(
      tester.getSize(find.byType(Checkbox)).width,
      greaterThanOrEqualTo(48),
    );
    await tester.tap(find.byType(Checkbox));
    expect(checked, isTrue);
    await tester.tap(find.byKey(const ValueKey('touch-select')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第二项').hitTestable().last);
    await tester.pumpAndSettle();
    expect(selected, 'b');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'dialog Escape returns focus and long content does not move its footer',
    (tester) async {
      final opener = FocusNode();
      addTearDown(opener.dispose);
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(380, 435);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: Builder(
              builder: (context) => OutlinedButton(
                focusNode: opener,
                autofocus: true,
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (context) => AckwrapDialog(
                    title: const Text('编辑'),
                    content: Column(
                      children: [for (var i = 0; i < 48; i++) Text('示例字段 $i')],
                    ),
                    actions: [
                      OutlinedButton(onPressed: () {}, child: const Text('保存')),
                    ],
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(opener.hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final save = find.widgetWithText(OutlinedButton, '保存');
      final position = tester.getTopLeft(save);
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, -340),
      );
      await tester.pumpAndSettle();
      expect(save.hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(save), position);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(AckwrapDialog), findsNothing);
      expect(opener.hasFocus, isTrue);
    },
  );

  testWidgets(
    'table keeps its 36px sticky heading and stacks on a narrow window',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(800, 580);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Scaffold(
            body: AckwrapTable(
              columns: const [('名称', 3), ('状态', 2)],
              rowCount: 40,
              cells: (_, i) => [AckwrapTableText('节点 $i'), const Text('启用')],
              compactRow: (_, i) => Text('节点 $i · 启用'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final heading = find
          .ancestor(of: find.text('名称'), matching: find.byType(Row))
          .first;
      final headingPosition = tester.getTopLeft(heading);
      expect(tester.getSize(heading).height + 8, 36);
      await tester.drag(find.byType(ListView), const Offset(0, -320));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(heading), headingPosition);
      tester.view.physicalSize = const Size(420, 550);
      await tester.pumpAndSettle();
      expect(find.text('名称'), findsNothing);
      expect(find.textContaining('· 启用'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Tab reveals a cell covered by the pinned action column', (
    tester,
  ) async {
    final start = FocusNode();
    final hidden = FocusNode();
    final action = FocusNode();
    for (final node in [start, hidden, action]) {
      addTearDown(node.dispose);
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: ackwrapTheme(Brightness.dark),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 500,
              child: AckwrapTable(
                columns: const [('名称', 260), ('状态', 260), ('操作', 180)],
                rowCount: 1,
                minimumWidth: 700,
                cardViewportWidth: 640,
                cellInset: 12,
                pinLastColumn: true,
                shrinkWrap: true,
                cells: (_, _) => [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton(
                      focusNode: start,
                      autofocus: true,
                      onPressed: () {},
                      child: const Text('名称按钮'),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: OutlinedButton(
                      focusNode: hidden,
                      onPressed: () {},
                      child: const Text('状态按钮'),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton(
                      focusNode: action,
                      onPressed: () {},
                      child: const Text('固定按钮'),
                    ),
                  ),
                ],
                compactRow: (_, _) => const Text('卡片'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final hiddenButton = find.widgetWithText(OutlinedButton, '状态按钮');
    final pinnedButton = find.widgetWithText(OutlinedButton, '固定按钮');
    final saved = tester.getTopLeft(pinnedButton);
    expect(start.hasFocus, isTrue);
    expect(hiddenButton.hitTestable(), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(hidden.hasFocus, isTrue);
    expect(hiddenButton.hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(pinnedButton), saved);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(action.hasFocus, isTrue);
    expect(pinnedButton.hitTestable(), findsOneWidget);
  });

  testWidgets('country flags share one cached atlas provider across sizes', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ackwrapTheme(Brightness.light),
        home: const Scaffold(
          body: Row(
            children: [
              AckwrapCountryFlag('US', size: 16),
              AckwrapCountryFlag('JP', size: 20),
              AckwrapCountryFlag('SG', size: 24),
            ],
          ),
        ),
      ),
    );
    final providers = tester
        .widgetList<Image>(find.byType(Image))
        .map((widget) => widget.image)
        .toSet();
    expect(providers, hasLength(1));
  });

  testWidgets(
    'mobile dialogs scope auto-focus to empty primary inputs and respect autoFocusInput',
    (tester) async {
      final mobileNode = FocusNode();
      final desktopNode = FocusNode();
      final suppressedNode = FocusNode();
      final afterSelectNode = FocusNode();
      final prefilledFirstNode = FocusNode();
      final prefilledSecondNode = FocusNode();
      final forcedPrefilledNode = FocusNode();
      final prefilled = TextEditingController(text: 'config.json');
      final forcedPrefilled = TextEditingController(text: 'config.json');
      for (final node in [
        mobileNode,
        desktopNode,
        suppressedNode,
        afterSelectNode,
        prefilledFirstNode,
        prefilledSecondNode,
        forcedPrefilledNode,
      ]) {
        addTearDown(node.dispose);
      }
      addTearDown(prefilled.dispose);
      addTearDown(forcedPrefilled.dispose);

      Future<void> openMobileDialog(Widget Function(BuildContext) build) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ackwrapTheme(
              Brightness.dark,
              density: AckwrapDensity.mobile,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: OutlinedButton(
                  onPressed: () =>
                      showDialog<void>(context: context, builder: build),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开'));
        await tester.pumpAndSettle();
      }

      await openMobileDialog(
        (_) => AckwrapDialog(
          focusClose: true,
          title: const Text('添加订阅'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(focusNode: mobileNode),
              const TextField(),
            ],
          ),
        ),
      );
      expect(mobileNode.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      await openMobileDialog(
        (_) => AckwrapDialog(
          autoFocusInput: false,
          title: const Text('搜索对话框'),
          content: TextField(focusNode: suppressedNode),
        ),
      );
      expect(suppressedNode.hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      await openMobileDialog(
        (_) => AckwrapDialog(
          title: const Text('下拉优先表单'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AckwrapSelect<String>(
                value: 'domain',
                items: const [
                  DropdownMenuItem(value: 'domain', child: Text('域名')),
                ],
                onChanged: (_) {},
              ),
              TextField(focusNode: afterSelectNode),
            ],
          ),
        ),
      );
      expect(afterSelectNode.hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      await openMobileDialog(
        (_) => AckwrapDialog(
          title: const Text('编辑配置名'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: prefilled, focusNode: prefilledFirstNode),
              TextField(focusNode: prefilledSecondNode),
            ],
          ),
        ),
      );
      expect(prefilledFirstNode.hasFocus, isFalse);
      expect(prefilledSecondNode.hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      await openMobileDialog(
        (_) => AckwrapDialog(
          autoFocusInput: true,
          title: const Text('强制聚焦预填项'),
          content: TextField(
            controller: forcedPrefilled,
            focusNode: forcedPrefilledNode,
          ),
        ),
      );
      expect(forcedPrefilledNode.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark, density: AckwrapDensity.compact),
          home: Builder(
            builder: (context) => Scaffold(
              body: OutlinedButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => AckwrapDialog(
                    focusClose: true,
                    title: const Text('添加订阅'),
                    content: TextField(focusNode: desktopNode),
                  ),
                ),
                child: const Text('桌面打开'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('桌面打开'));
      await tester.pumpAndSettle();
      expect(desktopNode.hasFocus, isFalse);
    },
  );
}
