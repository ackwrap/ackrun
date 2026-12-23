import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/desktop_settings_api.dart';
import 'package:ackwrap_desktop/ui/settings_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('validates and masks only literal bypass prefixes', () {
    String? target(String input) =>
        normalizedTrafficBypassValue(TrafficBypassKind.target, input);
    expect(target('192.0.2.199/25'), '192.0.2.128/25');
    expect(target('2001:db8:7:108::12/57'), '2001:db8:7:100::/57');
    for (final invalid in [
      '192.0.2.199',
      '192.0.2.199/33',
      'fixture.test/24',
      'fe80::1%eth0/64',
    ]) {
      expect(target(invalid), isNull);
    }
    expect(
      normalizedTrafficBypassValue(TrafficBypassKind.domain, ' FIXTURE.TEST. '),
      'fixture.test',
    );
    expect(
      normalizedTrafficBypassValue(
        TrafficBypassKind.domain,
        'https://fixture.test/',
      ),
      isNull,
    );
    expect(
      normalizedTrafficBypassValue(
        TrafficBypassKind.networkInterface,
        'fixture0.2',
      ),
      'fixture0.2',
    );
    expect(
      normalizedTrafficBypassValue(
        TrafficBypassKind.networkInterface,
        'fixture bad',
      ),
      isNull,
    );
    expect(validTrafficBypassRemark('two\nlines'), isFalse);
  });

  testWidgets(
    'wide rows, horizontal overflow and compact rows match the grid',
    (tester) async {
      final fixture = _Fixture();
      await _open(tester, fixture, const Size(1440, 860));
      expect(find.textContaining('请勿排除受保护设备接入的接口'), findsOneWidget);
      expect(tester.getSize(_key('traffic-bypass-list')).height, 148);
      expect(tester.getSize(_key('traffic-bypass-add')), const Size(111, 28));
      expect(tester.getSize(_key('traffic-bypass-save')), const Size(130, 28));
      final type = find.text('进程名称');
      final value = find.text('fixture-process');
      expect(tester.getTopLeft(value).dx - tester.getTopLeft(type).dx, 192);
      expect(
        tester.getSize(_key('traffic-bypass-delete-0')),
        const Size(40, 32),
      );

      tester.view.physicalSize = const Size(640, 790);
      await tester.pumpAndSettle();
      final horizontal = _key('traffic-bypass-horizontal');
      final scroll = tester
          .widget<SingleChildScrollView>(horizontal)
          .controller!;
      expect(scroll.position.maxScrollExtent, 144);
      await _tap(tester, _key('traffic-bypass-add'));
      await _press(tester, LogicalKeyboardKey.escape);
      await _press(tester, LogicalKeyboardKey.tab);
      expect(scroll.offset, greaterThan(0));

      tester.view.physicalSize = const Size(637, 790);
      await tester.pumpAndSettle();
      expect(find.textContaining('MAC 绑定不能与来源地址排除并用'), findsOneWidget);
      expect(horizontal, findsNothing);
      expect(_key('traffic-bypass-header'), findsNothing);
      expect(find.byType(AckwrapMobileTable), findsOneWidget);
      expect(tester.getSize(_key('traffic-bypass-list')).height, 119);
      expect(tester.getTopLeft(value).dx, tester.getTopLeft(type).dx);
      expect(
        tester.getTopLeft(type).dy,
        greaterThan(tester.getTopLeft(value).dy),
      );
      expect(fixture.reads, 1);
      expect(fixture.writes, isEmpty);
    },
  );

  testWidgets(
    'narrow dialog tabs to fields, Escape restores focus and Enter reopens',
    (tester) async {
      final fixture = _Fixture();
      await _open(tester, fixture, const Size(365, 650));
      final dialog = _key('traffic-bypass-dialog');
      await _tap(tester, _key('traffic-bypass-add'));
      expect(tester.getSize(dialog).width, 333);
      await _press(tester, LogicalKeyboardKey.tab);
      expect(
        FocusManager.instance.primaryFocus!.context
            ?.findAncestorWidgetOfExactType<AckwrapSelect<TrafficBypassKind>>(),
        isNotNull,
      );
      await _press(tester, LogicalKeyboardKey.tab);
      expect(
        tester.widget<TextField>(_match).focusNode!.hasPrimaryFocus,
        isTrue,
      );
      await tester.enterText(_match, 'cancelled-name');
      await _press(tester, LogicalKeyboardKey.escape);
      expect(dialog, findsNothing);
      await _press(tester, LogicalKeyboardKey.enter);
      expect(dialog, findsOneWidget);
      expect(tester.widget<TextField>(_match).controller!.text, isEmpty);
      expect(fixture.writes, isEmpty);
    },
  );

  testWidgets(
    'add and remove are local until an explicit save verifies every row',
    (tester) async {
      final fixture = _Fixture();
      await _open(tester, fixture, const Size(1440, 860));
      await _tap(tester, _key('traffic-bypass-save'));
      expect(fixture.writes, isEmpty);
      await _tap(tester, _key('traffic-bypass-delete-1'));
      await _tap(tester, _key('traffic-bypass-add'));
      await _select(tester, '目标 IP/CIDR');
      await tester.enterText(_match, 'not-a-prefix');
      await _tap(tester, _key('traffic-bypass-stage'));
      expect(find.textContaining('请输入带前缀长度'), findsOneWidget);
      expect(
        tester.widget<TextField>(_match).focusNode!.hasPrimaryFocus,
        isTrue,
      );
      await tester.enterText(_match, '192.0.2.139/24');
      await _tap(tester, _key('traffic-bypass-stage'));
      expect(find.text('192.0.2.139/24'), findsOneWidget);
      expect(find.text('fixture.test'), findsNothing);
      expect(fixture.writes, isEmpty);
      fixture.readback = [
        _initial.first,
        {'type': 'ip_cidr', 'value': '192.0.2.0/24'},
      ];
      await _tap(tester, _key('traffic-bypass-save'));
      expect(fixture.writes, [
        {
          'rules': [
            _initial.first,
            {'type': 'ip_cidr', 'value': '192.0.2.139/24', 'remark': ''},
          ],
        },
      ]);
      expect(fixture.reads, 3);
      expect(find.text('192.0.2.0/24'), findsOneWidget);
      expect(find.textContaining('流量排除设置已保存'), findsOneWidget);
    },
  );

  testWidgets('rejects normalized duplicates inside the dialog', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _open(tester, fixture, const Size(1440, 860));
    await _tap(tester, _key('traffic-bypass-add'));
    await _select(tester, '域名后缀');
    await tester.enterText(_match, ' FIXTURE.TEST. ');
    await _tap(tester, _key('traffic-bypass-stage'));
    expect(find.text('该排除项已存在。'), findsOneWidget);
    expect(fixture.writes, isEmpty);
  });

  testWidgets('interface changes require a stopped core even after staging', (
    tester,
  ) async {
    final fixture = _Fixture()..status = 'running';
    await _open(tester, fixture, const Size(1440, 860), coreStopped: false);
    await _tap(tester, _key('traffic-bypass-add'));
    await _select(tester, '网络接口');
    await tester.enterText(_match, 'fixture-tun');
    await _tap(tester, _key('traffic-bypass-stage'));
    expect(_canSave(tester), isFalse);
    expect(find.textContaining('须先停止核心'), findsOneWidget);
    await tester.pumpWidget(_app(fixture, coreStopped: true));
    await tester.pumpAndSettle();
    await _tap(tester, _key('traffic-bypass-save'));
    expect(fixture.writes, isEmpty);
    expect(find.text('请先停止核心，再保存接口排除。'), findsOneWidget);
    fixture.status = 'stopped';
    await _tap(tester, _key('traffic-bypass-save'));
    expect(fixture.writes, isEmpty);
    await _tap(tester, find.text('应用'));
    expect(fixture.writes.single['confirm_device_protection'], true);
    expect(fixture.writes.single['rules'], [
      ..._initial,
      {'type': 'interface', 'value': 'fixture-tun', 'remark': ''},
    ]);
  });

  testWidgets('stale whole-list edits cannot overwrite another client', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _open(tester, fixture, const Size(1440, 860));
    await _tap(tester, _key('traffic-bypass-delete-1'));
    fixture.rules = [
      ..._initial,
      {'type': 'process_name', 'value': 'other-fixture-process'},
    ];
    await _tap(tester, _key('traffic-bypass-save'));
    expect(fixture.writes, isEmpty);
    expect(find.textContaining('后端列表已变化'), findsOneWidget);
    expect(_canSave(tester), isFalse);
    await _tap(tester, find.text('重新读取'));
    expect(find.text('other-fixture-process'), findsOneWidget);
  });

  testWidgets('readback failure blocks another save without hiding the draft', (
    tester,
  ) async {
    final fixture = _Fixture()..failReadback = true;
    await _open(tester, fixture, const Size(1440, 860));
    await _tap(tester, _key('traffic-bypass-delete-1'));
    await _tap(tester, _key('traffic-bypass-save'));
    expect(fixture.writes, hasLength(1));
    expect(_canSave(tester), isFalse);
    expect(find.textContaining('无法核验保存结果'), findsOneWidget);
    expect(find.textContaining('private-fixture-error'), findsNothing);
    expect(find.text('fixture-process'), findsOneWidget);
    fixture.failReadback = false;
    await _tap(tester, find.text('重新读取'));
    expect(_canSave(tester), isTrue);
  });

  testWidgets(
    'unrecognized rules lock editing and a replaced API abandons preflight',
    (tester) async {
      final fixture = _Fixture()
        ..rules = [
          {'type': 'future_fixture_kind', 'value': 'fixture'},
        ];
      await _open(tester, fixture, const Size(1440, 860));
      expect(_canSave(tester), isFalse);
      expect(find.textContaining('无法读取已保存的流量排除'), findsOneWidget);
      fixture.rules = _initial;
      await _tap(tester, find.text('重新读取'));
      await _tap(tester, _key('traffic-bypass-delete-1'));
      final gate = fixture.readGate = Completer<void>();
      await _tap(tester, _key('traffic-bypass-save'));
      final replacement = _Fixture();
      await tester.pumpWidget(_app(replacement));
      await tester.pumpAndSettle();
      gate.complete();
      await tester.pumpAndSettle();
      expect(fixture.writes, isEmpty);
      expect(replacement.writes, isEmpty);
      expect(find.text('fixture.test'), findsOneWidget);
    },
  );
}

Finder _key(String name) => find.byKey(ValueKey(name));
Finder get _match => find.descendant(
  of: _key('traffic-bypass-value'),
  matching: find.byType(TextField),
);
bool _canSave(WidgetTester tester) =>
    tester.widget<AckwrapActionButton>(_key('traffic-bypass-save')).onPressed !=
    null;

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

Future<void> _select(WidgetTester tester, String label) async {
  await _tap(tester, _key('traffic-bypass-type'));
  await _tap(tester, find.text(label).last);
}

Future<void> _open(
  WidgetTester tester,
  _Fixture fixture,
  Size size, {
  bool coreStopped = true,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(_app(fixture, coreStopped: coreStopped));
  await tester.pumpAndSettle();
  await _tap(tester, _key('settings-bypass'));
}

Widget _app(_Fixture fixture, {bool coreStopped = true}) => MaterialApp(
  theme: ackwrapTheme(Brightness.dark),
  builder: (_, child) => AckwrapToastHost(child: child!),
  home: Scaffold(
    body: LayoutBuilder(
      builder: (_, constraints) => Padding(
        padding: EdgeInsets.only(left: constraints.maxWidth >= 1024 ? 224 : 0),
        child: SettingsPage(
          api: fixture.api,
          endpoint: Uri.parse('http://127.0.0.1:18080'),
          onConnection: () {},
          bypassCoreStopped: coreStopped,
        ),
      ),
    ),
  ),
);

const _initial = [
  {'type': 'process_name', 'value': 'fixture-process', 'remark': '合成进程'},
  {'type': 'domain_suffix', 'value': 'fixture.test', 'remark': '合成域名'},
];

class _Fixture {
  var rules = _initial;
  var reads = 0;
  var status = 'stopped';
  var failReadback = false;
  List<Map<String, String>>? readback;
  Completer<void>? readGate;
  final writes = <Map<String, Object?>>[];

  late final api = DesktopSettingsApi((method, segments, {query, body}) async {
    if (segments.join('/') == 'runtime') return {'status': status};
    if (segments.join('/') != 'settings/traffic-bypass') {
      throw const ApiException('private-fixture-error');
    }
    if (method == 'GET') {
      reads++;
      await readGate?.future;
      if (failReadback && writes.isNotEmpty) {
        throw const ApiException('private-fixture-error');
      }
      return {'rules': rules};
    }
    expect(method, 'PUT');
    writes.add(body!);
    rules = readback ?? (body['rules']! as List).cast<Map<String, String>>();
    return {'success': true};
  });
}
