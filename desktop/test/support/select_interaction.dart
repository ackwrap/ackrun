import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

/// Scroll the open menu, leaving the underlying field and page in place.
Future<void> tapMenuChoice(WidgetTester tester, String label) async {
  final item = find.widgetWithText(MenuItemButton, label);
  final element = tester.element(item);
  await Scrollable.of(
    element,
  ).position.ensureVisible(element.findRenderObject()!, alignment: .5);
  await tester.pump();
  await tester.tap(item);
}
