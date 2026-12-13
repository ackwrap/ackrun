// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ackwrap_ui/ackwrap_ui.dart';

void main() {
  Widget wrap(Widget child, {double width = 320, double textScale = 1.0}) =>
      MaterialApp(
        theme: ackwrapTheme(Brightness.light, density: AckwrapDensity.mobile),
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 640),
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(
            body: SizedBox(width: width, child: child),
          ),
        ),
      );

  testWidgets('expands inline details and keeps row actions independent', (
    tester,
  ) async {
    var actionCount = 0;
    await tester.pumpWidget(
      wrap(
        AckwrapMobileTable(
          columns: const [
            AckwrapMobileColumn('名称', horizontalPadding: 8),
            AckwrapMobileColumn(
              '状态',
              width: 58,
              align: TextAlign.center,
              cellAlignment: Alignment.center,
            ),
            AckwrapMobileColumn(
              '操作',
              width: 60,
              align: TextAlign.center,
              cellAlignment: Alignment.center,
            ),
          ],
          rowCount: 2,
          rowKey: (index) => ValueKey('row-$index'),
          cells: (context, index, scope) => [
            AckwrapMobileTitleCell(
              title: '节点组 $index',
              badge: const AckwrapMobilePill('手动'),
              subtitle: '香港 · 5 个节点',
            ),
            AckwrapMobileStatusChip(
              key: ValueKey('toggle-$index'),
              label: '启用',
              active: true,
              onPressed: () => actionCount++,
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AckwrapMobileIconBtn(
                  key: ValueKey('edit-$index'),
                  icon: Icons.edit_outlined,
                  label: '编辑',
                  onPressed: () => actionCount++,
                ),
                AckwrapMobileChevron(
                  key: ValueKey('expand-$index'),
                  expanded: scope.expanded,
                  onTap: scope.toggleExpanded,
                  label: '详情',
                ),
              ],
            ),
          ],
          expandedBuilder: (context, index) => AckwrapMobileDetailDrawer(
            items: [
              AckwrapMobileDetailItem('包含关键词', Text('HK|香港 #$index')),
              const AckwrapMobileDetailItem(
                '匹配规则',
                Text('完整长文本规则展示不截断'),
                fullWidth: true,
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('HK|香港 #0'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('toggle-0')));
    await tester.pump();
    expect(actionCount, 1);
    expect(find.text('HK|香港 #0'), findsNothing);

    await tester.tap(find.text('节点组 0'));
    await tester.pump();
    expect(find.text('HK|香港 #0'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('expand-1')));
    await tester.pump();
    expect(find.text('HK|香港 #0'), findsNothing);
    expect(find.text('HK|香港 #1'), findsOneWidget);
  });

  testWidgets(
    'clamps fixed columns under large text scaling without overflow',
    (tester) async {
      await tester.pumpWidget(
        wrap(
          width: 280,
          textScale: 1.8,
          AckwrapMobileTable(
            columns: const [
              AckwrapMobileColumn('#', width: 40, scaleWidth: false),
              AckwrapMobileColumn('服务器'),
              AckwrapMobileColumn('状态', width: 64),
              AckwrapMobileColumn('操作', width: 64),
            ],
            rowCount: 1,
            cells: (context, index, scope) => const [
              Text('1'),
              AckwrapMobileTitleCell(
                title: 'dns_cloudflare_very_long_tag_name',
                badge: AckwrapMobilePill(
                  'Domain suffix + Source IP CIDR + Process name',
                ),
                subtitle: 'https://cloudflare-dns.com/dns-query',
                monospaceSubtitle: true,
              ),
              AckwrapMobileStatusChip(label: '启用', active: true),
              Text('只读'),
            ],
            expandedBuilder: (context, index) =>
                const AckwrapMobileDetailDrawer(
                  items: [AckwrapMobileDetailItem('详情', Text('已展开'))],
                ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('dns_cloudflare_very_long_tag_name'), findsOneWidget);
      await tester.tap(find.text('dns_cloudflare_very_long_tag_name'));
      await tester.pump();
      expect(find.text('已展开'), findsOneWidget);
    },
  );
}
