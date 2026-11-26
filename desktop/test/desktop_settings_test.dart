import 'package:ackwrap_desktop/ackwrap_api.dart' show ApiException;
import 'package:ackwrap_desktop/desktop_settings_api.dart';
import 'package:ackwrap_desktop/ui/restart_schedule_dialog.dart';
import 'package:ackwrap_desktop/ui/settings_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('settings rows never expose URL paths, user information or queries', () {
    expect(
      settingsUrlLabel(
        'https://user:fixture@example.test/private?key=fixture#frag',
      ),
      'https://example.test/…',
    );
    expect(
      validSettingsUrl('https://user:fixture@example.test/private'),
      isFalse,
    );
    expect(validSettingsUrl('http://example.test', httpsOnly: true), isFalse);
  });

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
      _setSize(tester, const Size(1440, 1280));
      final fixture = _SettingsFixture();
      await tester.pumpWidget(_settings(fixture.api));
      await tester.pumpAndSettle();
      final ntp = _key('settings-ntp-card');
      final expandedHeight = tester.getSize(ntp).height;
      final host = find.descendant(
        of: _key('settings-ntp-server'),
        matching: find.byType(TextFormField),
      );
      final enable = find.descendant(
        of: _key('settings-ntp-enabled'),
        matching: find.byType(Checkbox),
      );
      expect(
        fixture.reads.where((path) => path == 'settings/ntp'),
        hasLength(1),
      );
      expect(fixture.writes, isEmpty);
      expect(find.text('编辑 NTP'), findsNothing);
      expect(host, findsOneWidget);
      await tester.enterText(host, 'http://invalid');
      await _tap(tester, _key('settings-ntp-save'));
      await tester.pumpAndSettle();
      expect(find.textContaining('不含端口或 URL'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(
              find.descendant(of: host, matching: find.byType(TextField)),
            )
            .focusNode!
            .hasPrimaryFocus,
        isTrue,
      );
      expect(fixture.writes, isEmpty);
      await _tap(tester, enable);
      expect(host, findsNothing);
      expect(tester.getSize(ntp).height, lessThan(expandedHeight));
      expect(fixture.writes, isEmpty);
      fixture.failNext = true;
      await _tap(tester, _key('settings-ntp-save'));
      expect(
        find.descendant(of: ntp, matching: find.textContaining('未能保存')),
        findsOneWidget,
      );
      expect(find.textContaining('fixture-secret'), findsNothing);
      await _tap(tester, _key('settings-ntp-save'));
      await tester.pumpAndSettle();
      expect(
        fixture.reads.where((path) => path == 'settings/ntp'),
        hasLength(2),
      );
      expect(fixture.writes.map((entry) => entry.path), [
        'settings/ntp',
        'settings/ntp',
      ]);
      expect(fixture.ntp['server'], 'time.example.test');
      expect(fixture.ntp['enabled'], false);
      expect(find.textContaining('NTP 设置已保存'), findsOneWidget);
    },
  );

  testWidgets(
    'general settings wrap at measured widths without losing drafts',
    (tester) async {
      _setSize(tester, const Size(1440, 1280));
      final fixture = _SettingsFixture();
      await tester.pumpWidget(_settings(fixture.api));
      await tester.pumpAndSettle();
      final first = _key('settings-connectivity-card');
      final next = _key('settings-geo-providers-card');
      final ntp = _key('settings-ntp-card');
      final host = find.descendant(
        of: _key('settings-ntp-server'),
        matching: find.byType(TextFormField),
      );
      expect(tester.getTopLeft(next).dy, tester.getTopLeft(first).dy);
      expect(tester.getSize(first).height, tester.getSize(next).height);
      expect(
        tester.getTopRight(first).dx -
            tester.getTopRight(_key('settings-add-target')).dx,
        closeTo(21, .1),
      );
      expect(tester.getSize(_key('settings-general')).height, 42);
      await tester.enterText(host, 'changed.example.test');

      tester.view.physicalSize = const Size(637, 790);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(next).dx, tester.getTopLeft(first).dx);
      expect(tester.getTopLeft(next).dy - tester.getBottomLeft(first).dy, 16);
      expect(
        tester.getTopLeft(ntp).dy,
        greaterThan(tester.getBottomLeft(next).dy),
      );
      expect(
        tester.getTopLeft(_key('settings-mcp')).dy,
        greaterThan(tester.getTopLeft(_key('settings-general')).dy),
      );

      await _tap(tester, _key('settings-mcp'));
      expect(find.text('Ackrun MCP'), findsOneWidget);
      expect(find.text('已关闭'), findsOneWidget);
      await _tap(tester, _key('settings-general'));
      expect(
        tester.widget<TextFormField>(host).controller!.text,
        'changed.example.test',
      );
      expect(
        fixture.reads.where((path) => path == 'settings/ntp'),
        hasLength(1),
      );
      expect(fixture.writes, isEmpty);
    },
  );

  testWidgets(
    'address editor returns keyboard focus and writes a target only on Save',
    (tester) async {
      _setSize(tester, const Size(365, 650));
      final fixture = _SettingsFixture();
      await tester.pumpWidget(_settings(fixture.api));
      await tester.pumpAndSettle();
      expect(find.textContaining('private-fixture-path'), findsNothing);
      final add = _key('settings-add-target');
      await _tap(tester, add);
      final dialog = _key('settings-editor-dialog');
      expect(tester.getSize(dialog).width, 333);
      final fields = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(fields.first).focusNode!.hasPrimaryFocus,
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(dialog, findsOneWidget);
      expect(fixture.writes, isEmpty);

      await tester.enterText(fields.first, '合成测速');
      await tester.enterText(fields.last, 'https://example.test/generate_204');
      await _tap(tester, find.widgetWithText(AckwrapActionButton, '保存'));
      final call = fixture.writes.single;
      expect(
        (call.method, call.path),
        ('POST', 'settings/connectivity-targets'),
      );
      expect(call.body, {
        'name': '合成测速',
        'url': 'https://example.test/generate_204',
        'enabled': true,
      });
      expect(dialog, findsNothing);
      expect(find.text('连通性地址已保存。'), findsOneWidget);
      expect(find.text('https://example.test/…'), findsOneWidget);
    },
  );

  testWidgets(
    'saving the selected test interval requires confirmation and only updates connectivity',
    (tester) async {
      _setSize(tester, const Size(1440, 1000));
      final fixture = _SettingsFixture();
      await tester.pumpWidget(_settings(fixture.api));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: _key('settings-test-interval'),
          matching: find.byType(TextFormField),
        ),
        '180',
      );
      final save = find.widgetWithText(AckwrapActionButton, '保存测速设置');
      await _tap(tester, save);
      expect(find.textContaining('自动生成并应用配置'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(fixture.writes, isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await _tap(
        tester,
        find.descendant(of: find.byType(AckwrapDialog), matching: save),
      );
      expect(fixture.writes.single.path, 'settings/connectivity');
      expect(fixture.connectivity['interval_seconds'], 180);
      expect(
        fixture.writes.single.body!['test_url'],
        fixture.connectivity['test_url'],
      );
      expect(find.text('测速设置已保存，配置由本机服务应用。'), findsOneWidget);
    },
  );

  testWidgets(
    'Geo provider validates custom mapping and closing an old editor cannot write',
    (tester) async {
      _setSize(tester, const Size(1440, 1050));
      final fixture = _SettingsFixture();
      final other = _SettingsFixture();
      await tester.pumpWidget(_settings(fixture.api));
      await tester.pumpAndSettle();
      await _tap(tester, _key('settings-add-provider'));
      expect(find.text('添加 GeoIP Provider'), findsOneWidget);
      final dialog = _key('settings-editor-dialog');
      expect(tester.getSize(dialog).width, 760);
      await _tap(
        tester,
        find.descendant(
          of: dialog,
          matching: find.byType(DropdownButtonFormField<String>),
        ),
      );
      await _tap(tester, find.text('自定义 JSON 接口').last);
      final fields = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.at(0), '合成归属地');
      await tester.enterText(fields.at(1), 'https://geo.example.test/{ip}');
      await tester.enterText(fields.at(3), '[]');
      await _tap(tester, find.widgetWithText(AckwrapActionButton, '保存'));
      expect(find.textContaining('请输入含 country'), findsOneWidget);
      expect(fixture.writes, isEmpty);
      await tester.enterText(fields.at(3), '{"country":"data.country"}');
      await _tap(tester, find.widgetWithText(AckwrapActionButton, '保存'));
      expect(fixture.writes.single.path, 'settings/geoip-providers');
      expect(fixture.writes.single.body!['mapping'], {
        'country': 'data.country',
      });
      expect(find.text('GeoIP Provider 已保存。'), findsOneWidget);

      await _tap(tester, _key('settings-add-provider'));
      await tester.pumpWidget(_settings(other.api));
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(fixture.writes, hasLength(1));
      expect(other.writes, isEmpty);
    },
  );

  testWidgets(
    'core auto-start writes only its partial setting and Geo source has no write',
    (tester) async {
      _setSize(tester, const Size(1440, 1240));
      final fixture = _SettingsFixture();
      await tester.pumpWidget(_settings(fixture.api));
      await tester.pumpAndSettle();
      final autoStart = _key('settings-auto-start');
      expect(tester.widget<Checkbox>(autoStart).value, isTrue);
      await _tap(tester, autoStart);
      expect(tester.widget<Checkbox>(autoStart).value, isFalse);
      final call = fixture.writes.single;
      expect((call.method, call.path), ('PUT', 'settings/general'));
      expect(call.body, {'auto_start_core': false});
      final source = find.byType(DropdownButtonFormField<GeoDataSource>);
      expect(
        tester.widget<DropdownButtonFormField<GeoDataSource>>(source).onChanged,
        isNull,
      );
    },
  );
}

Finder _key(String name) => find.byKey(ValueKey(name));

void _setSize(WidgetTester tester, Size size) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Widget _settings(DesktopSettingsApi api) => MaterialApp(
  theme: ackwrapTheme(Brightness.dark),
  builder: (_, child) => AckwrapToastHost(child: child!),
  home: Scaffold(
    body: SettingsPage(
      api: api,
      endpoint: Uri.parse('http://127.0.0.1:8080'),
      onConnection: () {},
    ),
  ),
);

class _SettingsFixture {
  final reads = <String>[];
  final writes = <({String method, String path, Map<String, Object?>? body})>[];
  var failNext = false;
  Map<String, Object?> ntp = {
    'enabled': true,
    'server': 'time.example.test',
    'server_port': 123,
    'interval': '30m',
    'detour': 'direct',
  };
  Map<String, Object?> connectivity = {
    'test_url':
        'https://probe.example.test/private-fixture-path?token=fixture-only',
    'interval_seconds': 300,
  };
  late final targets = <Map<String, Object?>>[
    {
      'id': 1,
      'name': '合成目标',
      'url': connectivity['test_url'],
      'enabled': true,
      'builtin': true,
    },
  ];
  final providers = <Map<String, Object?>>[
    {
      'id': 1,
      'name': '本机数据库',
      'template': 'builtin',
      'mapping': <String, Object?>{},
      'enabled': true,
      'is_default': true,
      'builtin': true,
    },
  ];
  final general = <String, Object?>{
    'auto_start_core': true,
    'geo_source': 'sagernet',
  };

  late final api = DesktopSettingsApi((method, parts, {query, body}) async {
    final path = parts.join('/');
    if (method == 'GET') {
      reads.add(path);
      return switch (path) {
        'settings/ntp' => ntp,
        'settings/connectivity' => connectivity,
        'settings/connectivity-targets' => targets,
        'settings/geoip-providers' => {
          'items': providers,
          'templates': [
            {'key': 'ip.sb', 'name': 'IP.SB'},
            {'key': 'custom', 'name': '自定义 JSON 接口'},
          ],
        },
        'settings/general' => general,
        'mcp/settings' => {
          'enabled': false,
          'token_configured': false,
          'endpoint_path': '/mcp',
        },
        _ => throw StateError('Unexpected fixture GET'),
      };
    }
    writes.add((method: method, path: path, body: body));
    if (failNext) {
      failNext = false;
      throw const ApiException('fixture-secret');
    }
    if (path == 'settings/ntp' && method == 'PUT') {
      ntp = body!;
    } else if (path == 'settings/connectivity' && method == 'PUT') {
      connectivity = body!;
    } else if (path == 'settings/connectivity-targets' && method == 'POST') {
      final row = {'id': targets.length + 1, 'builtin': false, ...body!};
      targets.add(row);
      return row;
    } else if (path == 'settings/geoip-providers' && method == 'POST') {
      final row = {'id': providers.length + 1, 'builtin': false, ...body!};
      providers.add(row);
      return row;
    } else if (path == 'settings/general' && method == 'PUT') {
      general.addAll(body!);
    } else {
      throw StateError('Unexpected fixture mutation');
    }
    return {'success': true};
  });
}
