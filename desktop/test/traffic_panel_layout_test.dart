import 'dart:ui' show BoxHeightStyle;

import 'package:ackwrap_desktop/management_api.dart';
import 'package:ackwrap_desktop/ui/traffic_panel.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('traffic metrics reflow from two to four columns', (
    tester,
  ) async {
    final memory = find.text('内存占用');
    final groups = find.text('策略组');
    await tester.pumpWidget(_panel(275));
    expect(
      tester.getCenter(find.text('11.28 MB')).dy,
      closeTo(tester.getCenter(memory).dy, 1),
    );
    for (final panel in [_panel(346), _panel(320, scale: 1.5)]) {
      await tester.pumpWidget(panel);
      expect(
        tester.getCenter(groups).dy,
        greaterThan(tester.getCenter(memory).dy),
      );
    }

    await tester.pumpWidget(_panel(720, scale: 1.5));
    expect(
      tester.getCenter(groups).dy,
      closeTo(tester.getCenter(memory).dy, 1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('enlarged metrics keep labels, numbers and units together', (
    tester,
  ) async {
    await tester.pumpWidget(
      _panel(276, scale: 2, brightness: Brightness.light),
    );
    for (final value in ['内存占用', '11.28 MB', '代理端口', '58104']) {
      final paragraph = _paragraph(tester, value);
      expect(_top(paragraph, 0), _top(paragraph, value.length - 1));
    }
    for (final icon in [
      Icons.link_rounded,
      Icons.memory_rounded,
      Icons.layers_outlined,
      Icons.electrical_services_rounded,
    ]) {
      expect(find.byIcon(icon), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });
}

Widget _panel(
  double width, {
  double scale = 1,
  Brightness brightness = Brightness.dark,
}) => MaterialApp(
  theme: ackwrapTheme(brightness),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: Scaffold(
    body: SingleChildScrollView(
      child: Center(
        child: SizedBox(
          width: width,
          child: const TrafficPanel(
            source: null,
            running: false,
            snapshot: DashboardConnections(
              activeCount: 1,
              uploadBytes: 0,
              downloadBytes: 0,
              memoryBytes: 11827937,
              flows: [],
            ),
            snapshotUnavailable: false,
            proxyPort: 58104,
          ),
        ),
      ),
    ),
  ),
);

RenderParagraph _paragraph(WidgetTester tester, String value) =>
    tester.renderObject<RenderParagraph>(find.text(value));

double _top(RenderParagraph paragraph, int offset) => paragraph
    .getBoxesForSelection(
      TextSelection(baseOffset: offset, extentOffset: offset + 1),
      boxHeightStyle: BoxHeightStyle.max,
    )
    .single
    .top;
