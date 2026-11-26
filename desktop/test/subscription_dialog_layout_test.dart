import 'package:ackwrap_desktop/library_options_api.dart';
import 'package:ackwrap_desktop/ui/source_subscription_dialog.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('subscription controls share type and align at ordinary sizes', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1055, 717);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_dialogHost());
    await tester.pumpAndSettle();

    Rect rect(String id) => tester.getRect(
      find.descendant(of: _field(id), matching: find.byType(InputDecorator)),
    );
    final name = rect('name');
    final agent = rect('user-agent');
    final mode = rect('sync-mode');
    final timeout = rect('sync-timeout');
    final time = rect('sync-time');
    final weekday = rect('sync-weekday');
    final panel = tester.getSize(
      find.byKey(const ValueKey('subscription-dialog-panel')),
    );
    expect(panel.width, 520);
    expect(panel.height, closeTo(408, 2));
    expect(name.width, closeTo(470, 1));
    expect(name.width, agent.width);
    expect(name.left, mode.left);
    expect(mode.bottom, lessThan(timeout.top));
    expect(name.width, timeout.width);
    expect(mode.width, closeTo(149, 1));
    expect(time.width, mode.width);
    expect(weekday.width, mode.width);
    expect(time.top, closeTo(mode.top, .01));
    expect(weekday.top, closeTo(mode.top, .01));
    expect(name.height, closeTo(agent.height, 1));
    expect(mode.height, closeTo(timeout.height, 1));
    expect(name.height, closeTo(34, 1));
    expect(tester.widget<TextFormField>(_field('sync-time')).enabled, isFalse);
    expect(
      tester
          .widget<DropdownButton<int>>(
            find.descendant(
              of: _field('sync-weekday'),
              matching: find.byType(DropdownButton<int>),
            ),
          )
          .onChanged,
      isNull,
    );

    final nameValue = tester.widget<EditableText>(
      find.descendant(of: _field('name'), matching: find.byType(EditableText)),
    );
    final agentValue = tester.widget<DropdownButton<String>>(
      find.descendant(
        of: _field('user-agent'),
        matching: find.byType(DropdownButton<String>),
      ),
    );
    expect(nameValue.style.fontSize, 12);
    expect(agentValue.style?.fontSize, 12);
    for (final label in ['取消', '保存']) {
      expect(
        tester.getSize(find.widgetWithText(OutlinedButton, label)),
        const Size(52, 32),
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('scrolling dialog reserves the WebUI gutter in a short window', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(637, 453);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_dialogHost());
    await tester.pumpAndSettle();
    final panel = tester.getSize(
      find.byKey(const ValueKey('subscription-dialog-panel')),
    );
    expect(panel, const Size(520, 421));
    final field = find.descendant(
      of: _field('name'),
      matching: find.byType(InputDecorator),
    );
    expect(tester.getSize(field), const Size(455, 34));
    expect(
      tester.getTopLeft(_field('sync-mode')).dy,
      lessThan(tester.getTopLeft(_field('sync-time')).dy),
    );
    final save = find.widgetWithText(OutlinedButton, '保存');
    final position = tester.getCenter(save);
    await tester.ensureVisible(_field('sync-timeout'));
    await tester.pumpAndSettle();
    expect(save.hitTestable(), findsOneWidget);
    expect(tester.getCenter(save), position);
  });

  testWidgets('narrow enlarged form keeps schedule and actions reachable', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(340, 460);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _dialogHost(scale: 1.45, brightness: Brightness.light),
    );
    await tester.pumpAndSettle();

    final mode = _field('sync-mode');
    await tester.ensureVisible(mode);
    await tester.pumpAndSettle();
    await tester.tap(mode);
    await tester.pumpAndSettle();
    await tester.tap(find.text('每周').hitTestable().last);
    await tester.pumpAndSettle();
    final time = _field('sync-time');
    final weekday = _field('sync-weekday');
    expect(tester.getTopLeft(time).dy, lessThan(tester.getTopLeft(weekday).dy));
    expect(tester.widget<TextFormField>(time).enabled, isTrue);
    await tester.ensureVisible(weekday);
    await tester.pumpAndSettle();
    expect(weekday.hitTestable(), findsOneWidget);
    expect(find.text('保存').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Finder _field(String id) => find.byKey(ValueKey('subscription-$id'));

Widget _dialogHost({
  double scale = 1,
  Brightness brightness = Brightness.dark,
}) => MaterialApp(
  theme: ackwrapTheme(brightness),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: const Scaffold(
    body: SourceSubscriptionDialog(options: LibrarySubscriptionOptions()),
  ),
);
