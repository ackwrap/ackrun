import 'dart:ui' show BoxHeightStyle;

import 'package:ackwrap_desktop/management_api.dart';
import 'package:ackwrap_desktop/ui/traffic_panel.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('metric rows grow and wrap between whole words and units', (
    tester,
  ) async {
    // Widget tests use Ahem, which is wider than the native Windows font.
    await tester.pumpWidget(_panel(390));
    final rows = find.byType(Table);
    expect(rows, findsNWidgets(2));
    expect(tester.getSize(rows.last).height, greaterThan(76));

    final label = _paragraph(tester, 'Ackwrap Go 内存');
    expect(_top(label, 0), _top(label, 6));
    expect(_top(label, 8), greaterThan(_top(label, 0)));
    expect(_top(label, 8), _top(label, 12));

    final bytes = _paragraph(tester, '11.28 MB');
    expect(_top(bytes, 0), _top(bytes, 4));
    expect(_top(bytes, 6), greaterThan(_top(bytes, 0)));
    final port = _paragraph(tester, '58104');
    expect(_top(port, 0), _top(port, 4));

    await tester.pumpWidget(_panel(720));
    expect(tester.getSize(rows.last).height, 76);
    final wideLabel = _paragraph(tester, 'Ackwrap Go 内存');
    expect(_top(wideLabel, 0), _top(wideLabel, 12));
    final wideBytes = _paragraph(tester, '11.28 MB');
    expect(_top(wideBytes, 0), _top(wideBytes, 6));
    expect(tester.takeException(), isNull);
  });

  testWidgets('enlarged metrics keep the whole port and label meaning', (
    tester,
  ) async {
    await tester.pumpWidget(_panel(276, scale: 2));
    expect(find.byType(Table), findsNWidgets(4));
    final shortLabel = find.text('Go 内存');
    expect(shortLabel, findsOneWidget);
    expect(find.byTooltip('Ackwrap Go 内存'), findsOneWidget);
    final port = _paragraph(tester, '58104');
    expect(_top(port, 0), _top(port, 4));
    expect(tester.takeException(), isNull);
  });
}

Widget _panel(double width, {double scale = 1}) => MaterialApp(
  theme: ackwrapTheme(Brightness.dark),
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
