import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/desktop_settings_api.dart';
import 'package:ackwrap_desktop/ui/settings_page.dart';
import 'package:ackwrap_desktop/ui/workspace_page_insets.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'phone only shows cache settings and checks for concurrent edits',
    (tester) async {
      final fixture = _Fixture();
      await _open(tester, fixture, const Size(390, 844), true);
      expect(find.textContaining('Clash API'), findsNothing);
      expect(_key('experimental-port'), findsNothing);
      expect(_key('experimental-secret'), findsNothing);
      expect(_key('experimental-generate'), findsNothing);
      expect(_key('experimental-reveal'), findsNothing);
      expect(_key('experimental-cache-enabled'), findsOneWidget);
      expect(_key('experimental-fake-ip'), findsOneWidget);
      await _tap(tester, _key('experimental-dns-cache'));
      await _tap(tester, _save);
      expect(fixture.writes.single, {
        ..._initial,
        'cache_file_store_dns': true,
      });

      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      expect(_key('experimental-port'), findsNothing);
      expect(_key('experimental-secret'), findsNothing);
      expect(_checked(tester, _key('experimental-dns-cache')), isTrue);
      fixture.state['cache_file_enabled'] = false;
      await _tap(tester, _key('experimental-fake-ip'));
      await _tap(tester, _save);
      expect(fixture.writes, hasLength(1));
      expect(_enabled(tester), isFalse);
    },
  );

  testWidgets('cache options stack below 640 px without losing edits', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _open(tester, fixture, const Size(640, 790));
    final fakeIp = _key('experimental-fake-ip');
    final dns = _key('experimental-dns-cache');
    expect(tester.getSize(_save), const Size(143, 28));
    expect(tester.getTopLeft(_save).dx, tester.getTopLeft(fakeIp).dx);
    expect(tester.getTopLeft(dns).dy, tester.getTopLeft(fakeIp).dy);
    expect(tester.getTopLeft(dns).dx - tester.getTopRight(fakeIp).dx, 12);
    await _tap(tester, dns);

    tester.view.physicalSize = const Size(637, 790);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(dns).dx, tester.getTopLeft(fakeIp).dx);
    expect(tester.getTopLeft(dns).dy - tester.getBottomLeft(fakeIp).dy, 12);
    expect(_checked(tester, dns), isTrue);
    expect(fixture.events, ['GET']);
  });

  for (final width in [1440.0, 365.0]) {
    testWidgets('keyboard traverses and activates the WebUI order at $width', (
      tester,
    ) async {
      final fixture = _Fixture();
      await _open(tester, fixture, Size(width, 650));
      expect(find.textContaining('Clash API'), findsNothing);
      expect(_key('experimental-port'), findsNothing);
      expect(_key('experimental-secret'), findsNothing);
      final cache = _key('experimental-cache-enabled');
      final label = find.descendant(of: cache, matching: find.byType(Text));
      Focus.of(tester.element(label)).requestFocus();
      await tester.pumpAndSettle();
      expect(_focusedIn(cache), isTrue);
      await _keyPress(tester, LogicalKeyboardKey.space);
      expect(_key('experimental-fake-ip'), findsNothing);
      expect(_key('experimental-dns-cache'), findsNothing);
      await _keyPress(tester, LogicalKeyboardKey.space);
      final fakeIp = _key('experimental-fake-ip');
      final dns = _key('experimental-dns-cache');
      expect(_checked(tester, fakeIp), isTrue);
      expect(_checked(tester, dns), isFalse);
      await _keyPress(tester, LogicalKeyboardKey.tab);
      expect(_focusedIn(fakeIp), isTrue);
      await _keyPress(tester, LogicalKeyboardKey.tab);
      expect(_focusedIn(dns), isTrue);
      await _keyPress(tester, LogicalKeyboardKey.space);
      expect(_checked(tester, dns), isTrue);
      expect(_focusedIn(dns), isTrue);
      await _keyPress(tester, LogicalKeyboardKey.tab);
      expect(_focusedIn(_save), isTrue);
      expect(fixture.events, ['GET']);
    });
  }

  testWidgets('explicit save ignores legacy dashboard fields and reads back', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _open(tester, fixture);
    await _tap(tester, _save);
    expect(fixture.writes, isEmpty);
    await _tap(tester, _key('experimental-cache-enabled'));
    fixture.state.addAll({
      'clash_api_enabled': true,
      'clash_api_port': '9090',
      'clash_api_external_ui': 'fixtures/changed-dashboard',
    });
    expect(fixture.events, ['GET']);

    final confirm = Completer<void>();
    fixture.onGet = (read) async {
      if (read == 3) await confirm.future;
    };
    await _tap(tester, _save);
    expect(fixture.events, ['GET', 'GET', 'PUT', 'GET']);
    expect(fixture.writes.single, {..._initial, 'cache_file_enabled': false});
    expect(_enabled(tester), isFalse);
    expect(find.text('实验性功能设置已保存'), findsNothing);
    confirm.complete();
    await tester.pumpAndSettle();
    expect(find.text('实验性功能设置已保存'), findsOneWidget);
    expect(_checked(tester, _key('experimental-cache-enabled')), isFalse);
    expect(find.textContaining('fixtures/changed-dashboard'), findsNothing);
    expect(find.textContaining('https://fixture.invalid'), findsNothing);
  });

  testWidgets('older services keep their non-default listener settings', (
    tester,
  ) async {
    final fixture = _Fixture()..state.addAll(_legacy);
    await _open(tester, fixture);
    expect(find.textContaining('Clash API'), findsNothing);
    expect(find.textContaining('fixture-only-sample'), findsNothing);
    await _tap(tester, _key('experimental-dns-cache'));
    await _tap(tester, _save);
    expect(fixture.writes.single, {
      ..._initial,
      ..._legacy,
      'cache_file_store_dns': true,
    });
  });

  testWidgets('load failure or malformed values never enable save', (
    tester,
  ) async {
    final fixture = _Fixture()
      ..state['cache_file_store_dns'] = 'false'
      ..onGet = (_) async => throw const ApiException('internal-fixture-error');
    await _open(tester, fixture);
    expect(find.textContaining('无法读取实验性功能设置'), findsOneWidget);
    expect(find.textContaining('internal-fixture-error'), findsNothing);
    expect(_save, findsNothing);
    fixture.onGet = null;
    await _tap(tester, find.text('重新读取'));
    expect(_save, findsNothing);
    fixture.state['cache_file_store_dns'] = false;
    await _tap(tester, find.text('重新读取'));
    expect(_enabled(tester), isTrue);
    expect(fixture.writes, isEmpty);
  });

  testWidgets('concurrent secret changes block the whole-settings write', (
    tester,
  ) async {
    final fixture = _Fixture()..state.addAll(_legacy);
    await _open(tester, fixture);
    await _tap(tester, _key('experimental-fake-ip'));
    fixture.state['clash_api_secret'] = 'changed-outside-fixture';
    await _tap(tester, _save);
    expect(fixture.writes, isEmpty);
    expect(_enabled(tester), isFalse);
    expect(find.textContaining('后端设置已变化，未保存'), findsOneWidget);
    expect(_checked(tester, _key('experimental-fake-ip')), isFalse);
    await _tap(tester, find.text('重新读取'));
    expect(_enabled(tester), isTrue);
    expect(_checked(tester, _key('experimental-fake-ip')), isTrue);
  });

  for (final lostReadback in [true, false]) {
    testWidgets('unknown commit outcome locks save (lost GET: $lostReadback)', (
      tester,
    ) async {
      final fixture = _Fixture();
      await _open(tester, fixture);
      if (lostReadback) {
        fixture.onGet = (read) async {
          if (read > 2) throw const ApiException('private-fixture-response');
        };
      } else {
        fixture.onWrite = (body) async {
          fixture.state = {...body, 'cache_file_store_dns': true};
        };
      }
      await _tap(tester, _key('experimental-fake-ip'));
      await _tap(tester, _save);
      expect(fixture.writes, hasLength(1));
      expect(find.textContaining('无法核验保存结果'), findsOneWidget);
      expect(find.text('实验性功能设置已保存'), findsNothing);
      expect(find.textContaining('private-fixture-response'), findsNothing);
      expect(_enabled(tester), isFalse);
      expect(_checked(tester, _key('experimental-fake-ip')), isFalse);
      fixture.onGet = null;
      await _tap(tester, find.text('重新读取'));
      expect(_enabled(tester), isTrue);
      expect(fixture.writes, hasLength(1));
    });
  }

  testWidgets(
    'rejected save checks the baseline, masks errors and keeps edits',
    (tester) async {
      final fixture = _Fixture()
        ..onWrite = (_) async =>
            throw const ApiException('private-fixture-response');
      await _open(tester, fixture);
      await _tap(tester, _key('experimental-fake-ip'));
      await _tap(tester, _save);
      expect(fixture.events, ['GET', 'GET', 'PUT', 'GET']);
      expect(_enabled(tester), isTrue);
      expect(_checked(tester, _key('experimental-fake-ip')), isFalse);
      expect(find.textContaining('未能保存实验性功能设置'), findsOneWidget);
      expect(find.textContaining('private-fixture-response'), findsNothing);
    },
  );

  testWidgets('replacing the connection abandons an unsubmitted save', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _open(tester, fixture);
    final pending = Completer<void>();
    fixture.onGet = (_) => pending.future;
    await _tap(tester, _key('experimental-fake-ip'));
    await _tap(tester, _save);
    final replacement = _Fixture();
    await tester.pumpWidget(_app(replacement));
    await tester.pumpAndSettle();
    pending.complete();
    await tester.pumpAndSettle();
    expect(_checked(tester, _key('experimental-fake-ip')), isTrue);
    expect(fixture.events, ['GET', 'GET']);
    expect(replacement.events, ['GET']);
  });
}

Finder _key(String key) => find.byKey(ValueKey(key));
Finder get _save => _key('experimental-save');
bool _enabled(WidgetTester tester) =>
    tester.widget<AckwrapActionButton>(_save).onPressed != null;

bool _checked(WidgetTester tester, Finder finder) => tester
    .widget<Checkbox>(
      find.descendant(of: finder, matching: find.byType(Checkbox)),
    )
    .value!;

bool _focusedIn(Finder finder) {
  final target = finder.evaluate().single;
  final focus = FocusManager.instance.primaryFocus?.context;
  var focused = identical(focus, target);
  focus?.visitAncestorElements((element) {
    focused |= identical(element, target);
    return !focused;
  });
  return focused;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _keyPress(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

Future<void> _open(
  WidgetTester tester,
  _Fixture fixture, [
  Size size = const Size(1440, 860),
  bool mobile = false,
]) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(_app(fixture, mobile: mobile));
  await tester.pumpAndSettle();
  await _tap(tester, _key('settings-experimental'));
}

Widget _app(_Fixture fixture, {bool mobile = false}) => MaterialApp(
  theme: ackwrapTheme(
    Brightness.dark,
    density: mobile ? AckwrapDensity.mobile : AckwrapDensity.compact,
  ),
  builder: (_, child) => AckwrapToastHost(
    child: mobile
        ? SystemVpnScope(
            connected: false,
            pending: false,
            label: 'VPN',
            toggle: null,
            child: child!,
          )
        : child!,
  ),
  home: Scaffold(
    body: LayoutBuilder(
      builder: (_, constraints) => Padding(
        padding: EdgeInsets.only(left: constraints.maxWidth >= 1024 ? 224 : 0),
        child: SettingsPage(
          api: fixture.api,
          endpoint: Uri.parse('http://127.0.0.1:18080'),
          onConnection: mobile ? null : () {},
        ),
      ),
    ),
  ),
);

const _legacy = <String, Object?>{
  'clash_api_enabled': true,
  'clash_api_port': '19091',
  'clash_api_secret': 'fixture-only-sample',
};
const _initial = <String, Object?>{
  'cache_file_enabled': true,
  'cache_file_store_fakeip': true,
  'cache_file_store_dns': false,
};

class _Fixture {
  var state = {..._initial};
  final events = <String>[];
  final writes = <Map<String, Object?>>[];
  Future<void> Function(int)? onGet;
  Future<void> Function(Map<String, Object?>)? onWrite;
  var reads = 0;

  late final api = DesktopSettingsApi((method, path, {query, body}) async {
    if (path.join('/') != 'settings/experimental') {
      throw const ApiException('unavailable fixture setting');
    }
    events.add(method);
    if (method == 'GET') {
      reads++;
      await onGet?.call(reads);
      return {...state};
    }
    expect(method, 'PUT');
    writes.add(body!);
    final write = onWrite;
    if (write == null) {
      state = {...body};
    } else {
      await write(body);
    }
    return {'success': true};
  });
}
