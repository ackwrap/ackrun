import 'dart:async' show Completer;
import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/routing_api.dart';
import 'package:ackwrap_desktop/ui/routing_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/geo_rule_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  for (final width in [1440, 420]) {
    testWidgets('rule sharing and import over loopback at $width px', (
      tester,
    ) async {
      await _withPage(tester, width, (fixture) async {
        final copied = <String>[];
        _mockClipboard(tester, (text) async => copied.add(text));
        final menu = _has(find.byTooltip('展开规则操作'));
        expect(menu, width < 640);
        await _action(tester, '分享');
        await _until(
          tester,
          () => _has(find.text('规则分享码已复制，共 2 条自定义规则')),
          'copy acknowledgement',
        );
        expect(copied.length, 1);
        expect(copied.single == fixture.sharedRuleCode, isTrue);
        expect(find.text(copied.single), findsNothing);
        expect(
          fixture.calls.where((call) => call['path'] == '/api/v1/rules/share'),
          hasLength(1),
        );
        expect(fixture.writes, isEmpty);

        final field = _key('routing-import-code'),
            submit = _key('routing-import-submit'),
            panel = _key('routing-import-dialog');
        await _action(tester, '导入');
        expect(find.text('导入规则分享码'), findsOneWidget);
        final dialogWidth = tester.getSize(panel).width;
        final codeHeight = tester.getSize(field).height;
        expect(dialogWidth, closeTo(width >= 640 ? 760 : width - 32, .1));
        expect(codeHeight, 224);
        expect(_button(tester, submit).onPressed, isNull);
        await tester.enterText(field, ' \n ');
        await tester.pump();
        expect(_button(tester, submit).onPressed, isNull);
        await tester.enterText(field, GeoRuleFixture.importRuleCode);
        await tester.pump();
        expect(_button(tester, submit).onPressed, isNotNull);
        await _tap(tester, find.text('取消'));
        await _until(tester, () => !_has(panel), 'cancelled import dialog');
        expect(fixture.writes, isEmpty);

        await _action(tester, '导入');
        expect(_code(tester), isEmpty);
        await tester.enterText(field, GeoRuleFixture.invalidRuleCode);
        await tester.pump();
        await _tap(tester, submit);
        await _until(
          tester,
          () => _has(find.text('规则导入失败：请检查分享码的格式、版本或规则内容。')),
          'HTTP 400 feedback',
        );
        expect(_code(tester) == GeoRuleFixture.invalidRuleCode, isTrue);
        expect(find.textContaining(GeoRuleFixture.privateError), findsNothing);
        expect(fixture.writes.single['status'], 400);
        expect(fixture.rules[3]!['values'], ['before.example.invalid']);
        expect(fixture.rules.containsKey(5), isFalse);

        final gate = fixture.holdImport = Completer<void>();
        await tester.enterText(field, GeoRuleFixture.importRuleCode);
        await tester.pump();
        await _tap(tester, submit);
        await _until(
          tester,
          () => fixture.writes.length == 2,
          'import received',
        );
        expect(find.text('导入中…'), findsOneWidget);
        expect(_button(tester, submit).onPressed, isNull);
        expect(tester.widget<TextField>(field).readOnly, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(panel, findsOneWidget);
        expect(fixture.rules.containsKey(5), isFalse);
        gate.complete();

        await _until(
          tester,
          () => _has(find.text('规则导入完成：新增 1，更新 1')) && !_has(panel),
          'confirmed merge',
        );
        await _expectMergedRows(tester);
        expect(fixture.writes.map((call) => call['fixtureCode']), [
          'invalid',
          'valid',
        ]);
        expect(fixture.writes.map((call) => call['status']), [400, 200]);
        final after = fixture.calls.indexOf(fixture.writes.last) + 1;
        expect(fixture.calls[after], {
          'method': 'GET',
          'path': '/api/v1/rules',
          'status': 200,
        });

        if (Platform.environment['ACKWRAP_RULE_SHARE_EVIDENCE']
            case final root?) {
          await tester.runAsync(() async {
            await File('$root/flutter-$width.json').writeAsString(
              const JsonEncoder.withIndent('  ').convert({
                'width': width,
                'height': 900,
                'dialogWidth': dialogWidth,
                'codeHeight': codeHeight,
                'menu': menu,
                'copied': true,
                'cancelWrites': 0,
                ...fixture.receipt,
              }),
            );
          });
        }
      });
    });
  }

  testWidgets('an acknowledged import with failed readback cannot be resent', (
    tester,
  ) async {
    await _withPage(tester, 900, (fixture) async {
      fixture.failImportReadback = true;
      await _action(tester, '导入');
      await tester.enterText(
        _key('routing-import-code'),
        GeoRuleFixture.importRuleCode,
      );
      await tester.pump();
      await _tap(tester, _key('routing-import-submit'));
      await _until(
        tester,
        () => _has(find.textContaining('服务已确认导入，但列表读取失败')),
        'readback failure',
      );
      expect(_button(tester, _key('routing-import-submit')).onPressed, isNull);
      expect(find.textContaining('规则导入完成'), findsNothing);
      expect(find.textContaining(GeoRuleFixture.privateError), findsNothing);
      expect(fixture.writes.single['status'], 200);
      await _tap(tester, find.widgetWithText(AckwrapActionButton, '关闭'));
      await _until(
        tester,
        () => _has(_key('routing-rule:5')),
        'list recovered',
      );
      await _expectMergedRows(tester);
      expect(fixture.writes, hasLength(1));
    });
  });

  testWidgets('clipboard failure is not reported as a successful share', (
    tester,
  ) async {
    await _withPage(tester, 900, (fixture) async {
      _mockClipboard(
        tester,
        (_) async => throw PlatformException(code: 'busy'),
      );
      await _action(tester, '分享');
      await _until(
        tester,
        () => _has(find.text('无法复制规则分享码，请检查剪贴板后重试。')),
        'clipboard failure',
      );
      expect(find.textContaining('规则分享码已复制'), findsNothing);
      expect(
        fixture.calls.where((call) => call['path'] == '/api/v1/rules/share'),
        hasLength(1),
      );
      expect(fixture.writes, isEmpty);
    });
  });

  test('empty and oversized codes cannot reach the server', () async {
    final api = RoutingApi((method, path, {query, body}) async {
      fail(
        'Import must validate the size and presence before making a request',
      );
    });
    await expectLater(api.importRules(' \n'), throwsArgumentError);
    await expectLater(api.importRules('测' * (350 * 1024)), throwsArgumentError);
  });
}

Future<void> _expectMergedRows(WidgetTester tester) async {
  final order = [1, 3, 5, 2, 4];
  for (final (index, id) in order.indexed) {
    final row = _key('routing-rule:$id');
    expect(row, findsOneWidget);
    if (index > 0) {
      final previous = tester.getTopLeft(
        _key('routing-rule:${order[index - 1]}'),
      );
      expect(tester.getTopLeft(row).dy, greaterThan(previous.dy));
    }
  }
  for (final (id, label) in [
    (2, 'keep.example.invalid'),
    (3, 'after.example.invalid'),
    (5, 'new.example.invalid'),
    (4, 'proxy'),
  ]) {
    expect(
      find.descendant(of: _key('routing-rule:$id'), matching: find.text(label)),
      findsOneWidget,
    );
  }
}

void _mockClipboard(WidgetTester tester, Future<void> Function(String) set) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      await set((call.arguments as Map)['text'] as String);
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
}

Future<void> _withPage(
  WidgetTester tester,
  int width,
  Future<void> Function(GeoRuleFixture) run,
) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(width.toDouble(), 900);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final fixture = (await tester.runAsync(
    () => GeoRuleFixture.start(sharing: true),
  ))!;
  final client = AckwrapApi(baseUri: fixture.base, token: GeoRuleFixture.token);
  try {
    await tester.pumpWidget(
      MaterialApp(
        theme: ackwrapTheme(Brightness.dark),
        builder: (_, child) => AckwrapToastHost(child: child!),
        home: Scaffold(
          body: RoutingPage(api: RoutingApi(client.workspaceRequest)),
        ),
      ),
    );
    await _until(tester, () => _has(_key('routing-rule:3')), 'initial rules');
    await run(fixture);
    expect(fixture.unexpected, isEmpty);
    expect(tester.takeException(), isNull);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    client.close();
    await tester.runAsync(fixture.close);
  }
}

Finder _key(String name) => find.byKey(ValueKey(name));
bool _has(Finder finder) => finder.evaluate().isNotEmpty;
AckwrapActionButton _button(WidgetTester tester, Finder finder) =>
    tester.widget<AckwrapActionButton>(finder);
String _code(WidgetTester tester) =>
    tester.widget<TextField>(_key('routing-import-code')).controller!.text;

Future<void> _action(WidgetTester tester, String label) async {
  final menu = find.byTooltip('展开规则操作');
  if (_has(menu)) {
    await _tap(tester, menu);
    await _tap(tester, find.widgetWithText(MenuItemButton, label));
  } else {
    await _tap(tester, find.widgetWithText(AckwrapActionButton, label));
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
  await tester.pump(const Duration(milliseconds: 250));
  await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
  await tester.tap(finder);
  await tester.pump(const Duration(milliseconds: 250));
  await tester.pump();
}

Future<void> _until(
  WidgetTester tester,
  bool Function() ready,
  String phase,
) async {
  for (var attempt = 0; attempt < 150; attempt++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (ready()) {
      await tester.pump(const Duration(milliseconds: 250));
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
  }
  fail('Missing result: $phase');
}
