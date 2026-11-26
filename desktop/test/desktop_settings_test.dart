import 'package:ackwrap_desktop/ackwrap_api.dart' show ApiException;
import 'package:ackwrap_desktop/desktop_settings_api.dart';
import 'package:ackwrap_desktop/ui/restart_schedule_dialog.dart';
import 'package:ackwrap_desktop/ui/settings_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('schedule keeps editing on failure, then saves a weekly plan', (
    tester,
  ) async {
    final calls = <Map<String, Object?>>[];
    final api = DesktopSettingsApi((method, path, {query, body}) async {
      expect(path, ['settings', 'core-restart']);
      if (method == 'GET') {
        return {'mode': 'daily', 'time': '04:00:00', 'weekday': 1};
      }
      expect(method, 'PUT');
      calls.add(body!);
      if (calls.length == 1) throw const ApiException('private-fixture-error');
      return body;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: ackwrapTheme(Brightness.dark),
        builder: (_, child) => AckwrapToastHost(child: child!),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showRestartSchedule(context, api),
              child: const Text('定时重启'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('定时重启'));
    await tester.pumpAndSettle();
    expect(find.text('04:00'), findsOneWidget);
    await tester.tap(find.byType(DropdownButtonFormField<RestartMode>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('每周').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('周五').last);
    await tester.pumpAndSettle();
    final time = find.byType(TextFormField);
    await tester.enterText(time, '25:00');
    await tester.tap(find.text('保存计划'));
    await tester.pumpAndSettle();
    expect(find.textContaining('有效的 24 小时时间'), findsOneWidget);
    expect(calls, isEmpty);

    await tester.enterText(time, '06:10');
    await tester.tap(find.text('保存计划'));
    await tester.pumpAndSettle();
    expect(find.textContaining('未能确认定时重启'), findsOneWidget);
    expect(find.textContaining('private-fixture-error'), findsNothing);
    await tester.tap(find.text('保存计划'));
    await tester.pumpAndSettle();
    expect(find.byType(AckwrapDialog), findsNothing);
    expect(calls, [
      for (var i = 0; i < 2; i++)
        {'mode': 'weekly', 'time': '06:10:00', 'weekday': 5},
    ]);
    expect(find.textContaining('周五 06:10'), findsOneWidget);
  });

  testWidgets(
    'only an explicit save changes NTP, and then refreshes settings',
    (tester) async {
      Map<String, Object?> stored = {
        'enabled': true,
        'server': '127.0.0.1',
        'server_port': 123,
        'interval': '30m',
        'detour': 'direct',
      };
      var reads = 0;
      var writes = 0;
      final api = DesktopSettingsApi((method, path, {query, body}) async {
        expect(path, ['settings', 'ntp']);
        if (method == 'GET') {
          reads++;
          return stored;
        }
        writes++;
        expect(method, 'PUT');
        stored = body!;
        return {'success': true};
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          builder: (_, child) => AckwrapToastHost(child: child!),
          home: Scaffold(
            body: SettingsPage(
              api: api,
              endpoint: Uri.parse('http://127.0.0.1:8080'),
              onConnection: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('每 30m'), findsOneWidget);
      expect((reads, writes), (1, 0));
      await tester.tap(find.text('编辑 NTP'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextFormField).first,
        'http://invalid',
      );
      await tester.tap(find.text('保存 NTP 设置'));
      await tester.pumpAndSettle();
      expect(find.textContaining('不含端口或 URL'), findsOneWidget);
      expect(writes, 0);
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存 NTP 设置'));
      await tester.pumpAndSettle();
      expect((reads, writes), (2, 1));
      expect(stored['server'], '127.0.0.1');
      expect(stored['enabled'], false);
      expect(find.text('未启用'), findsOneWidget);
      expect(find.textContaining('NTP 设置已保存'), findsOneWidget);
    },
  );
}
