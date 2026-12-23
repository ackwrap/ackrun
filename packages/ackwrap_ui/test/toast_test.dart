import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('$brightness toast floats above the page without blocking it', (
      tester,
    ) async {
      final host = GlobalKey<AckwrapToastHostState>();
      var pressed = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(brightness),
          builder: (_, child) => AckwrapToastHost(
            key: host,
            labelForKind: (kind) => switch (kind) {
              AckwrapToastKind.success => '成功',
              AckwrapToastKind.error => '失败',
              AckwrapToastKind.info => '提示',
            },
            child: child!,
          ),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.only(top: 100),
                child: Builder(
                  builder: (context) => FilledButton(
                    onPressed: () {
                      if (++pressed == 1) {
                        AckwrapToastHost.show(
                          context,
                          '已保存',
                          kind: AckwrapToastKind.success,
                        );
                      }
                    },
                    child: const Text('执行操作'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final trigger = find.text('执行操作');
      final position = tester.getCenter(trigger);
      await tester.tap(trigger);
      await tester.pumpAndSettle();
      final success = _toast('已保存');
      final bounds = tester.getRect(success);
      expect(bounds.top, 80);
      expect(bounds.width, 320);
      expect(bounds.height, closeTo(71, 2));
      expect(bounds.center.dx, position.dx);
      expect(bounds.contains(position), isTrue);
      expect(tester.getCenter(trigger), position);
      await tester.tap(trigger);
      expect(pressed, 2);

      host.currentState!.show('保存失败', kind: AckwrapToastKind.error);
      await tester.pumpAndSettle();
      final failure = _toast('保存失败');
      expect(tester.getTopLeft(failure).dy, bounds.bottom + 12);
      expect(find.text('失败'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(success, findsNothing);
      expect(tester.getTopLeft(failure).dy, 80);
      await tester.pump(const Duration(seconds: 2));
      expect(failure, findsNothing);
      expect(tester.getCenter(trigger), position);
    });
  }

  testWidgets(
    'toast wraps inside a phone safe area and honors reduced motion',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(350, 600);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final host = GlobalKey<AckwrapToastHostState>();
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.light, density: AckwrapDensity.touch),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              padding: const EdgeInsets.fromLTRB(12, 24, 8, 0),
              textScaler: const TextScaler.linear(2),
              disableAnimations: true,
            ),
            child: AckwrapToastHost(key: host, child: child!),
          ),
          home: const Scaffold(),
        ),
      );
      const message = '这是用来验证窄窗口、系统大字号和安全区域的提示。';
      host.currentState!.show(message);
      await tester.pump();
      final toast = _toast(message);
      final bounds = tester.getRect(toast);
      expect(bounds.topLeft, const Offset(28, 104));
      expect(bounds.right, 326);
      expect(bounds.height, greaterThan(72));
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 3));
      expect(toast, findsNothing);

      host.currentState!.show(message);
      await tester.pump();
      expect(toast, findsOneWidget);
      host.currentState!.clear();
      await tester.pump();
      expect(toast, findsNothing);
    },
  );
}

Finder _toast(String message) => find.ancestor(
  of: find.text(message),
  matching: find.byWidgetPredicate(
    (widget) => widget is Semantics && widget.properties.liveRegion == true,
  ),
);
