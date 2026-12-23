import 'dart:ui' as ui;

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('$brightness uses WebUI colors for the selected navigation', (
      tester,
    ) async {
      const paintKey = ValueKey('navigation-paint');
      var pressed = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(brightness),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: paintKey,
                child: SizedBox(
                  width: 200,
                  child: AckwrapNavigationItem(
                    label: '控制面板',
                    icon: Icons.dashboard_outlined,
                    selected: true,
                    onPressed: () => pressed++,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(paintKey),
      );
      final pixels = await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          int at(int x, int y) => data.getUint32((y * image.width + x) * 4);
          return (at(185, 10), at(27, 10), at(7, 22));
        } finally {
          image.dispose();
        }
      });
      expect(
        pixels!.$3,
        brightness == Brightness.light ? 0x8c602fff : 0xffd29dff,
      );
      expect(
        pixels.$1,
        brightness == Brightness.light ? pixels.$2 : isNot(pixels.$2),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(pressed, 1);
    });
  }
}
