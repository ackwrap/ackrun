import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart' show ApiException;
import 'package:ackwrap_desktop/management_api.dart';
import 'package:ackwrap_desktop/ui/configuration_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('selects and backs up the file without an implicit reload', (
    tester,
  ) async {
    _setDesktopSize(tester);
    final pendingSelect = Completer<void>();
    final api = _FakeConfigApi()..selectBarrier = pendingSelect.future;
    var reloads = 0;
    var changes = 0;
    await tester.pumpWidget(
      _host(api, onReload: () => reloads++, onChanged: () => changes++),
    );
    await tester.pumpAndSettle();
    expect(find.text('当前选用：primary.json'), findsOneWidget);
    expect(find.text('已选用'), findsOneWidget);
    expect(find.text('1.5 KiB'), findsOneWidget);
    expect(find.text('2026-11-02 12:34'), findsNWidgets(2));
    expect(find.textContaining('不会启动核心'), findsWidgets);

    final select = find.byKey(const ValueKey('config-select:alternate.json'));
    await tester.ensureVisible(select);
    await tester.tap(select);
    // A second tap before the next frame must not enqueue another write.
    await tester.tap(select);
    await tester.pump();
    expect(api.selectedNames, ['alternate.json']);
    expect(tester.widget<OutlinedButton>(select).onPressed, isNull);
    expect(_outlinedButton(tester, '重载当前配置').onPressed, isNull);

    pendingSelect.complete();
    await tester.pumpAndSettle();
    expect(find.text('当前选用：alternate.json'), findsOneWidget);
    expect(find.text('已选用 alternate.json，未重载核心。'), findsOneWidget);
    expect(changes, 1);
    expect(reloads, 0);

    await _tap(tester, '备份所选配置');
    expect(api.backups, 1);
    expect(find.textContaining('今日备份已就绪'), findsOneWidget);
    expect(reloads, 0);
    await _tap(tester, '重载当前配置');
    expect(reloads, 1);
  });

  testWidgets('validates the port and explicitly saves a validated candidate', (
    tester,
  ) async {
    _setDesktopSize(tester);
    final api = _FakeConfigApi();
    var reloads = 0;
    var changes = 0;
    await tester.pumpWidget(
      _host(api, onReload: () => reloads++, onChanged: () => changes++),
    );
    await tester.pumpAndSettle();
    expect(_outlinedButton(tester, '保存为 JSON').onPressed, isNull);

    final port = find.byKey(const ValueKey('generation-mixed-port'));
    await tester.enterText(port, '70000');
    await _tap(tester, '生成并校验');
    expect(find.textContaining('1–65535'), findsOneWidget);
    expect(api.generatedPorts, isEmpty);

    await tester.enterText(port, '8100');
    await _tapDropdown(tester, 'generation-outbound', '策略（proxy）');
    final tun = find.byKey(const ValueKey('generation-tun-ipv4'));
    await tester.enterText(tun, 'fd00::1/126');
    await _tap(tester, '生成并校验');
    expect(api.generatedPorts, isEmpty);
    expect(find.text('请输入相应地址族的 CIDR。'), findsOneWidget);
    await tester.enterText(tun, '198.18.0.1/30');
    await _tap(tester, '生成并校验');
    expect(api.generatedPorts, [8100]);
    expect(api.generatedOutbounds, ['proxy']);
    expect(api.generatedTunIpv4, ['198.18.0.1/30']);
    expect(api.savedNames, isEmpty);
    expect(find.text('候选已校验，可保存'), findsOneWidget);
    expect(find.text('模块化配置预览'), findsOneWidget);
    expect(find.text('路由规则 3'), findsOneWidget);
    expect(find.text('完整配置已生成并校验通过。'), findsOneWidget);
    expect(changes, 0);

    await tester.enterText(port, '8101');
    await tester.pumpAndSettle();
    expect(_outlinedButton(tester, '保存为 JSON').onPressed, isNull);
    expect(find.text('模块化配置预览'), findsNothing);
    expect(find.text('候选已校验，可保存'), findsNothing);
    await _tap(tester, '生成并校验');
    expect(api.generatedPorts, [8100, 8101]);

    await _tap(tester, '保存为 JSON');
    final filename = find.byKey(const ValueKey('config-save-filename'));
    await tester.enterText(filename, '../outside.json');
    await _tap(tester, '保存并选用');
    expect(find.textContaining('不含路径'), findsOneWidget);
    expect(api.savedNames, isEmpty);

    await tester.enterText(filename, 'CON.JSON');
    await _tap(tester, '保存并选用');
    expect(find.textContaining('不能使用系统保留名'), findsOneWidget);
    expect(api.savedNames, isEmpty);

    await tester.enterText(filename, 'desktop.JSON');
    await _tap(tester, '保存并选用');
    expect(api.savedNames, ['desktop.json']);
    expect(find.text('当前选用：desktop.json'), findsOneWidget);
    expect(find.text('已保存并选用 desktop.json，未重载核心。'), findsOneWidget);
    expect(_outlinedButton(tester, '保存为 JSON').onPressed, isNull);
    expect(changes, 1);
    expect(reloads, 0);
  });

  testWidgets('requires explicit overwrite and recovers after failed save', (
    tester,
  ) async {
    _setDesktopSize(tester);
    const rawError = 'raw save detail synthetic fixture';
    final api = _FakeConfigApi()..saveError = const ApiException(rawError);
    await tester.pumpWidget(_host(api));
    await tester.pumpAndSettle();
    await _tap(tester, '生成并校验');
    await _tap(tester, '保存为 JSON');
    final filename = find.byKey(const ValueKey('config-save-filename'));
    await tester.enterText(filename, 'PRIMARY.JSON');
    await tester.pumpAndSettle();
    expect(find.text('同名文件已存在。确认后将覆盖原文件。'), findsOneWidget);
    expect(find.text('保存并选用'), findsNothing);
    expect(api.savedNames, isEmpty);

    await _tap(tester, '取消');
    expect(api.savedNames, isEmpty);
    expect(_outlinedButton(tester, '保存为 JSON').onPressed, isNotNull);
    await _tap(tester, '保存为 JSON');
    await tester.enterText(filename, 'primary.json');
    await tester.pumpAndSettle();
    await _tap(tester, '覆盖并选用');
    expect(api.savedNames, ['primary.json']);
    expect(find.textContaining('未确认保存结果'), findsOneWidget);
    expect(find.textContaining(rawError), findsNothing);
    expect(_outlinedButton(tester, '保存为 JSON').onPressed, isNull);

    api.saveError = null;
    await _tap(tester, '生成并校验');
    expect(api.generatedPorts, [null, null]);
    await _tap(tester, '保存为 JSON');
    expect(find.text('primary.json'), findsWidgets);
    await _tap(tester, '覆盖并选用');
    expect(api.savedNames, ['primary.json', 'primary.json']);
    expect(find.textContaining('已保存并选用'), findsOneWidget);
  });

  testWidgets('confirms a name collision discovered after filename entry', (
    tester,
  ) async {
    _setDesktopSize(tester);
    final api = _FakeConfigApi();
    await tester.pumpWidget(_host(api));
    await tester.pumpAndSettle();
    await _tap(tester, '生成并校验');
    await _tap(tester, '保存为 JSON');
    await tester.enterText(
      find.byKey(const ValueKey('config-save-filename')),
      'new.json',
    );
    api.addFile('new.json');
    await _tap(tester, '保存并选用');
    expect(api.savedNames, isEmpty);
    expect(find.text('覆盖同名文件？'), findsOneWidget);
    await _tap(tester, '覆盖并选用');
    expect(api.savedNames, ['new.json']);
  });

  testWidgets(
    'locks stored modes while running and asks before switching TUN',
    (tester) async {
      _setDesktopSize(tester);
      final api = _FakeConfigApi();
      Future<void> show({required bool stopped}) async {
        await tester.pumpWidget(_host(api, coreStopped: stopped));
        await tester.pumpAndSettle();
      }

      await show(stopped: false);
      expect(_modeControl(tester, 'proxy').value, 'rule');
      expect(_modeControl(tester, 'proxy').onChanged, isNull);
      expect(_modeControl(tester, 'inbound').onChanged, isNull);
      expect(find.text('已存储：规则'), findsOneWidget);
      await _tap(tester, '全局');
      expect(api.proxyWrites, isEmpty);

      await show(stopped: true);
      await _tap(tester, '全局');
      expect(api.proxyWrites, ['global']);
      expect(_modeControl(tester, 'proxy').value, 'global');

      await _tap(tester, '双入站');
      expect(find.text('改用 TUN + Mixed 入站？'), findsOneWidget);
      expect(find.textContaining('管理员权限'), findsWidgets);
      expect(find.textContaining('不会自动修改系统代理'), findsOneWidget);
      expect(api.inboundWrites, isEmpty);

      // A newer runtime snapshot can arrive while the dialog is open.
      await show(stopped: false);
      await _tap(tester, '确认切换');
      expect(api.inboundWrites, isEmpty);
      expect(find.textContaining('核心状态已变化'), findsOneWidget);
      await show(stopped: true);
      await _tap(tester, '双入站');
      await _tap(tester, '确认切换');
      expect(api.inboundWrites, ['tun_mixed']);
      expect(_modeControl(tester, 'inbound').value, 'tun_mixed');
      expect(find.text('已存储：TUN + Mixed'), findsOneWidget);
    },
  );

  testWidgets('keeps the stored mode on a conflict and sanitizes the error', (
    tester,
  ) async {
    _setDesktopSize(tester);
    const rawError = 'raw mode detail synthetic fixture';
    final api = _FakeConfigApi()
      ..proxyError = const ApiException(rawError, statusCode: 409);
    await tester.pumpWidget(_host(api));
    await tester.pumpAndSettle();
    await _tap(tester, '直连');
    expect(api.proxyWrites, ['direct']);
    expect(_modeControl(tester, 'proxy').value, 'rule');
    expect(find.textContaining('服务拒绝切换模式'), findsOneWidget);
    expect(find.textContaining(rawError), findsNothing);
  });

  testWidgets('a refresh requested during a write is not lost', (tester) async {
    _setDesktopSize(tester);
    final api = _FakeConfigApi();
    final pendingSelect = Completer<void>();
    api.selectBarrier = pendingSelect.future;
    await tester.pumpWidget(_host(api));
    await tester.pumpAndSettle();
    final select = find.byKey(const ValueKey('config-select:alternate.json'));
    await tester.tap(select);
    await tester.pump();

    final readsBefore = api.fileReads;
    await tester.pumpWidget(_host(api, refreshRevision: 1));
    expect(api.fileReads, readsBefore);
    api.proxyMode = 'direct';
    pendingSelect.complete();
    await tester.pumpAndSettle();
    expect(api.fileReads, greaterThan(readsBefore));
    expect(find.text('已存储：直连'), findsOneWidget);
  });

  testWidgets('narrow dark page and save dialog stay usable with larger text', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(355, 510);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      _host(_FakeConfigApi(), themeMode: ThemeMode.dark, textScale: 1.4),
    );
    await tester.pumpAndSettle();
    final scroller = find
        .descendant(
          of: find.byKey(const ValueKey('configuration-scroll')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('生成并校验'),
      170,
      scrollable: scroller,
    );
    await _tap(tester, '生成并校验');
    await tester.scrollUntilVisible(
      find.text('保存为 JSON'),
      170,
      scrollable: scroller,
    );
    await _tap(tester, '保存为 JSON');
    expect(find.text('保存生成配置'), findsOneWidget);
    expect(find.byKey(const ValueKey('config-save-filename')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Widget _host(
  DesktopConfigApi api, {
  bool coreStopped = true,
  int refreshRevision = 0,
  VoidCallback? onReload,
  VoidCallback? onChanged,
  ThemeMode themeMode = ThemeMode.light,
  double textScale = 1,
}) => MaterialApp(
  themeMode: themeMode,
  theme: ackwrapTheme(Brightness.light),
  darkTheme: ackwrapTheme(Brightness.dark),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(textScaler: TextScaler.linear(textScale)),
    child: AckwrapToastHost(child: child!),
  ),
  home: Scaffold(
    body: Column(
      children: [
        Expanded(
          child: ConfigurationPage(
            key: ValueKey(api),
            api: api,
            coreStopped: coreStopped,
            canReload: true,
            onReload: onReload ?? () {},
            onChanged: onChanged ?? () {},
            refreshRevision: refreshRevision,
          ),
        ),
      ],
    ),
  ),
);

void _setDesktopSize(WidgetTester tester) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(1140, 940);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Future<void> _tap(WidgetTester tester, String text) async {
  final target = find.text(text);
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _tapDropdown(WidgetTester tester, String key, String value) async {
  final target = find.byKey(ValueKey(key));
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
  await tester.tap(find.text(value).hitTestable().last);
  await tester.pumpAndSettle();
}

OutlinedButton _outlinedButton(WidgetTester tester, String text) =>
    tester.widget(find.widgetWithText(OutlinedButton, text));

AckwrapModeGroup _modeControl(WidgetTester tester, String name) =>
    tester.widget(find.byKey(ValueKey('config-mode-$name')));

class _FakeConfigApi implements DesktopConfigApi {
  final _fileNames = ['primary.json', 'alternate.json'];
  final selectedNames = <String>[];
  final generatedPorts = <int?>[];
  final generatedOutbounds = <String?>[];
  final generatedTunIpv4 = <String?>[];
  final savedNames = <String>[];
  final proxyWrites = <String>[];
  final inboundWrites = <String>[];
  String proxyMode = 'rule';
  String inboundMode = 'mixed';
  String _selected = 'primary.json';
  Object? saveError;
  Object? proxyError;
  Future<void>? selectBarrier;
  int backups = 0;
  int fileReads = 0;

  void addFile(String name) => _fileNames.add(name);

  @override
  Future<List<DesktopConfigFile>> listConfigFiles() async {
    fileReads++;
    return [
      for (final name in _fileNames)
        DesktopConfigFile(
          name: name,
          active: name == _selected,
          sizeBytes: name == 'primary.json' ? 1536 : 335,
          updatedAt: DateTime(2026, 11, 2, 12, 34),
        ),
    ];
  }

  @override
  Future<String> getProxyMode() async => proxyMode;

  @override
  Future<String> getInboundMode() async => inboundMode;

  @override
  Future<void> setProxyMode(String mode) async {
    proxyWrites.add(mode);
    if (proxyError case final error?) throw error;
    proxyMode = mode;
  }

  @override
  Future<void> setInboundMode(String mode) async {
    inboundWrites.add(mode);
    inboundMode = mode;
  }

  @override
  Future<void> selectConfig(String name) async {
    selectedNames.add(name);
    await selectBarrier;
    _selected = name;
  }

  @override
  Future<ConfigGenerationDefaults> getGenerationDefaults() async => (
    outbound: 'direct',
    mixedPort: 7890,
    logLevel: 'info',
    tunIpv4: '198.18.0.1/30',
    tunIpv6: 'fd00::1/126',
  );

  @override
  Future<Map<ConfigModule, int>> generateConfiguration({
    int? mixedPort,
    String? outbound,
    String? logLevel,
    String? tunIpv4,
    String? tunIpv6,
  }) async {
    generatedPorts.add(mixedPort);
    generatedOutbounds.add(outbound);
    generatedTunIpv4.add(tunIpv4);
    return const {ConfigModule.routingRules: 3};
  }

  @override
  Future<void> saveGeneratedConfig(String name) async {
    savedNames.add(name);
    if (saveError case final error?) throw error;
    if (!_fileNames.contains(name)) _fileNames.add(name);
    _selected = name;
  }

  @override
  Future<void> backupConfig() async => backups++;
}
