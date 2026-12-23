import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart' show ApiException;
import 'package:ackwrap_desktop/desktop_settings_api.dart';
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_desktop/ui/restart_schedule_dialog.dart';
import 'package:ackwrap_desktop/ui/settings_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('existing settings failures follow the new language', (
    tester,
  ) async {
    initializeDesktopLanguage(const [Locale('en')]);
    addTearDown(() => initializeDesktopLanguage(const [Locale('zh')]));
    _setSize(tester, const Size(1440, 1024));
    var reads = 0;
    final api = DesktopSettingsApi((method, path, {query, body}) async {
      expect(method, 'GET');
      reads++;
      throw const ApiException('fixture setting unavailable');
    });
    await tester.pumpWidget(_settings(api));
    await tester.pumpAndSettle();
    expect(find.text('Could not read this setting. Try again.'), findsWidgets);
    final before = reads;

    initializeDesktopLanguage(const [Locale('zh')]);
    await tester.pumpWidget(_settings(api));
    await tester.pumpAndSettle();
    expect(find.text('无法读取此项设置，请重试。'), findsWidgets);
    expect(find.text('Could not read this setting. Try again.'), findsNothing);
    expect(reads, before);
  });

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
    await tester.tap(find.bySubtype<FormField<RestartMode>>());
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, '每周'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySubtype<FormField<int>>());
    await tester.pumpAndSettle();
    final friday = find.widgetWithText(MenuItemButton, '周五');
    await tester.ensureVisible(friday);
    await tester.pumpAndSettle();
    await tester.tap(friday);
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
      expect(tester.getSize(_key('settings-general')), const Size(96, 32));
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
          matching: find.byType(AckwrapSelect<String>),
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
    'core auto-start writes only its partial setting and leaves Geo unchanged',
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
      expect(_geoValue(tester), GeoDataSource.sagernet);
      expect(_geoField(tester).enabled, isTrue);
    },
  );

  testWidgets(
    'Geo matches the 640 px selector breakpoint without writing on resize',
    (tester) async {
      final fixture = _SettingsFixture();
      await _openGeneral(tester, fixture);
      final field = _key('settings-geo-source');
      final label = _key('settings-geo-source-label');
      final box = _key('settings-geo-source-box');
      expect(tester.getSize(field), const Size(208, 34));
      for (final width in [1440.0, 1024.0, 640.0, 637.0, 365.0]) {
        tester.view.physicalSize = Size(width, 1240);
        await tester.pumpAndSettle();
        expect(tester.getSize(field).height, 34);
        expect(tester.getTopRight(box).dx - tester.getTopRight(field).dx, 17);
        if (width >= 640) {
          expect(
            tester.getTopLeft(field).dx,
            greaterThan(tester.getTopLeft(label).dx),
          );
          expect(
            tester.getTopLeft(field).dy,
            lessThan(tester.getBottomLeft(label).dy),
          );
        } else {
          expect(tester.getTopLeft(field).dx, tester.getTopLeft(label).dx);
          expect(
            tester.getTopLeft(field).dy - tester.getBottomLeft(label).dy,
            18,
          );
        }
      }
      expect(fixture.generalCalls, ['GET']);
      expect(fixture.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Geo requires a different selection and locks both controls until readback',
    (tester) async {
      final pending = Completer<void>();
      final fixture = _SettingsFixture()..beforeGeoWrite = () => pending.future;
      await _openGeneral(tester, fixture);
      await _tap(tester, _key('settings-geo-source'));
      expect(find.text('Loyalsoldier'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(fixture.generalCalls, ['GET']);
      await _chooseGeo(tester, 'SagerNet（默认）');
      expect(fixture.generalCalls, ['GET']);

      await _tap(tester, _key('settings-geo-source'));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(fixture.generalCalls, ['GET', 'GET', 'PUT']);
      final call = fixture.writes.single;
      expect((call.method, call.path), ('PUT', 'settings/general'));
      expect(call.body, {'geo_source': 'loyalsoldier'});
      expect(_geoValue(tester), GeoDataSource.loyalsoldier);
      expect(_geoField(tester).enabled, isFalse);
      expect(
        tester.widget<Checkbox>(_key('settings-auto-start')).onChanged,
        isNull,
      );
      expect(find.text('正在下载并校验 Geo 数据，请稍候…'), findsOneWidget);
      expect(find.textContaining('Geo 数据来源已切换'), findsNothing);

      pending.complete();
      await tester.pumpAndSettle();
      expect(fixture.generalCalls, ['GET', 'GET', 'PUT', 'GET']);
      expect(_geoValue(tester), GeoDataSource.loyalsoldier);
      expect(_geoField(tester).enabled, isTrue);
      expect(fixture.general['auto_start_core'], isTrue);
      expect(find.textContaining('Geo 数据来源已切换'), findsOneWidget);
      expect(_key('settings-geo-source-progress'), findsNothing);
    },
  );

  testWidgets(
    'Geo rejection restores the read-back source without exposing server text',
    (tester) async {
      final fixture = _SettingsFixture()
        ..geoWriteError = const ApiException(
          'fixture-private-message',
          statusCode: 500,
        );
      fixture.general['geo_source'] = 'loyalsoldier';
      await _openGeneral(tester, fixture);
      await _chooseGeo(tester, 'SagerNet（默认）');
      expect(fixture.generalCalls, ['GET', 'GET', 'PUT', 'GET']);
      expect(fixture.writes.single.body, {'geo_source': 'sagernet'});
      expect(_geoValue(tester), GeoDataSource.loyalsoldier);
      expect(find.text('Geo 数据来源切换失败，已保留原来源。'), findsOneWidget);
      expect(find.textContaining('fixture-private-message'), findsNothing);
      expect(_geoField(tester).enabled, isTrue);
    },
  );

  testWidgets(
    'Geo refuses to write when the starting source changed on the backend',
    (tester) async {
      final fixture = _SettingsFixture();
      await _openGeneral(tester, fixture);
      fixture.general['geo_source'] = 'loyalsoldier';
      await _chooseGeo(tester, 'Loyalsoldier');
      expect(fixture.generalCalls, ['GET', 'GET']);
      expect(fixture.writes, isEmpty);
      expect(_geoValue(tester), GeoDataSource.loyalsoldier);
      expect(find.textContaining('未发送切换请求'), findsOneWidget);
    },
  );

  testWidgets('a lost Geo write response requires reread, never auto-retries', (
    tester,
  ) async {
    final fixture = _SettingsFixture()..loseGeoWriteResponse = true;
    await _openGeneral(tester, fixture);
    await _chooseGeo(tester, 'Loyalsoldier');
    expect(fixture.generalCalls, ['GET', 'GET', 'PUT', 'GET']);
    expect(_geoField(tester).enabled, isFalse);
    expect(find.textContaining('无法确认 Geo 数据来源切换结果'), findsOneWidget);
    expect(find.textContaining('Geo 数据来源已切换'), findsNothing);
    await _tap(tester, find.text('重新读取'));
    expect(fixture.generalCalls, ['GET', 'GET', 'PUT', 'GET', 'GET']);
    expect(_geoValue(tester), GeoDataSource.loyalsoldier);
    expect(_geoField(tester).enabled, isTrue);
    expect(fixture.writes, hasLength(1));
  });

  testWidgets(
    'a replaced connection cannot send the old pending Geo selection',
    (tester) async {
      final fixture = _SettingsFixture(), replacement = _SettingsFixture();
      await _openGeneral(tester, fixture);
      final pending = Completer<void>();
      fixture.beforeGeneralRead = () => pending.future;
      await _chooseGeo(tester, 'Loyalsoldier');
      expect(fixture.generalCalls, ['GET', 'GET']);
      await tester.pumpWidget(_settings(replacement.api));
      await tester.pumpAndSettle();
      pending.complete();
      await tester.pumpAndSettle();
      expect(fixture.writes, isEmpty);
      expect(replacement.generalCalls, ['GET']);
      expect(_geoValue(tester), GeoDataSource.sagernet);
      expect(_key('settings-geo-source-progress'), findsNothing);
    },
  );
}

Future<void> _openGeneral(WidgetTester tester, _SettingsFixture fixture) async {
  _setSize(tester, const Size(1440, 1240));
  await tester.pumpWidget(_settings(fixture.api));
  await tester.pumpAndSettle();
}

Future<void> _chooseGeo(WidgetTester tester, String label) async {
  await _tap(tester, _key('settings-geo-source'));
  await _tap(tester, find.text(label).last);
}

FormField<GeoDataSource> _geoField(WidgetTester tester) =>
    tester.widget(_key('settings-geo-source'));

GeoDataSource? _geoValue(WidgetTester tester) => tester
    .state<FormFieldState<GeoDataSource>>(_key('settings-geo-source'))
    .value;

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
  final generalCalls = <String>[];
  Future<void> Function()? beforeGeneralRead, beforeGeoWrite;
  ApiException? geoWriteError;
  bool loseGeoWriteResponse = false;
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
      if (path == 'settings/general') {
        generalCalls.add('GET');
        await beforeGeneralRead?.call();
        return {...general};
      }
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
      generalCalls.add('PUT');
      final isGeo = body?.containsKey('geo_source') == true;
      if (isGeo) {
        await beforeGeoWrite?.call();
        if (geoWriteError case final error?) throw error;
      }
      general.addAll(body!);
      if (isGeo && loseGeoWriteResponse) {
        throw const ApiException('fixture-lost-response');
      }
    } else {
      throw StateError('Unexpected fixture mutation');
    }
    return {'success': true};
  });
}
