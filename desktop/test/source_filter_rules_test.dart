import 'dart:async';

import 'package:ackwrap_desktop/source_filter_rules_api.dart';
import 'package:ackwrap_desktop/ui/source_filter_rules.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('filter controls preserve masked patterns and verify writes', (
    tester,
  ) async {
    const pattern = r'^synthetic\.invalid$';
    var record = <String, Object?>{
      'id': 4,
      'name': 'Fixture filter',
      'target': 'server',
      'pattern': pattern,
      'enabled': true,
    };
    final writes = <(String, Map<String, Object?>?)>[];
    final invalid = Completer<Object?>();
    var failList = true;
    final api = SourceFilterRulesApi((method, path, {body, query}) async {
      expect(path.take(2), ['settings', 'node-filters']);
      if (method == 'GET') {
        if (failList) throw StateError('Fixture list unavailable');
        return [if (record.isNotEmpty) record];
      }
      writes.add((method, body));
      if (method == 'DELETE') {
        record = {};
        return {'success': true};
      }
      if (body!['pattern'] == '[') return invalid.future;
      return record = {'id': 4, ...body};
    });

    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(637, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        theme: ackwrapTheme(Brightness.dark),
        builder: (_, child) => AckwrapToastHost(child: child!),
        home: Scaffold(
          body: SingleChildScrollView(
            child: SourceFilterRules(
              api: api,
              active: true,
              refreshRevision: 0,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('无法读取节点过滤规则。'), findsOneWidget);
    expect(find.text('暂无过滤规则'), findsNothing);
    failList = false;
    await _tap(tester, '重试');
    expect(find.byType(AckwrapMobileTable), findsOneWidget);
    expect(find.byType(AckwrapTableCard), findsNothing);
    expect(find.text(pattern), findsNothing);
    await _tap(tester, '启用');
    expect(find.text('停用'), findsOneWidget);
    expect(writes.single.$2!['pattern'], pattern);

    await _tap(tester, '编辑');
    final input = find.byKey(const ValueKey('source-filter-pattern'));
    final editable = tester.widget<EditableText>(
      find.descendant(of: input, matching: find.byType(EditableText)),
    );
    expect(editable.controller.text, isEmpty);
    expect(editable.obscureText, isTrue);
    await _tap(tester, '保存');
    expect(writes.last.$2!['pattern'], pattern);

    await _tap(tester, '删除');
    await _tap(tester, '取消');
    expect(writes.where((entry) => entry.$1 == 'DELETE'), isEmpty);
    await _tap(tester, '删除');
    await _tap(tester, '确认删除');
    expect(find.text('暂无过滤规则'), findsOneWidget);

    await _tap(tester, '添加规则');
    await tester.enterText(
      find.byKey(const ValueKey('source-filter-name')),
      'New fixture',
    );
    await tester.enterText(input, '[');
    await _tap(tester, '导入规则');
    expect(tester.widget<TextFormField>(input).enabled, isFalse);
    invalid.completeError(const FormatException('Invalid fixture expression'));
    await tester.pumpAndSettle();
    expect(find.byType(AckwrapDialog), findsOneWidget);
    expect(find.textContaining('无法保存过滤规则'), findsOneWidget);
    await tester.enterText(input, r'^example fixture');
    await _tap(tester, '导入规则');
    expect(find.text('New fixture'), findsOneWidget);
    expect(find.text(r'^example fixture'), findsNothing);
  });
}

Future<void> _tap(WidgetTester tester, String text) async {
  final byText = find.text(text);
  final label = byText.evaluate().isNotEmpty ? byText : find.byTooltip(text);
  await tester.ensureVisible(label);
  await tester.tap(label);
  await tester.pumpAndSettle();
}
