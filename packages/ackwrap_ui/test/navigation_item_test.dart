import 'dart:ui' as ui;

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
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
          return (at(150, 15), at(1, 22));
        } finally {
          image.dispose();
        }
      });
      expect(
        pixels,
        brightness == Brightness.light
            ? (0xd4d1d9ff, 0x007affff)
            : (0x422f23ff, 0xff8c38ff),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(pressed, 1);
    });
  }
}
