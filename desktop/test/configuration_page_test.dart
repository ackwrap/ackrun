import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart'
    show ApiException, ConfigValidationException;
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_desktop/management_api.dart';
import 'package:ackwrap_desktop/ui/configuration_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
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
    await _tap(tester, '配置文件与模式');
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

  testWidgets(
    'restores the latest backup only after confirmation and readback',
    (tester) async {
      _setDesktopSize(tester);
      final api = _FakeConfigApi()..backupList = [_latestBackup];
      var changes = 0;
      var reloads = 0;
      await tester.pumpWidget(
        _host(api, onReload: () => reloads++, onChanged: () => changes++),
      );
      await tester.pumpAndSettle();
      await _tap(tester, '配置文件与模式');
      await _tap(tester, '查看备份');
      expect(find.text(_latestBackup.fileName), findsOneWidget);
      expect(find.textContaining('最新 · '), findsOneWidget);
      await _tap(tester, '恢复最新备份');
      expect(find.text('目标文件：alternate.json'), findsOneWidget);
      await _tap(tester, '返回列表');
      expect(api.restoreWrites, 0);
      expect(api.backupReads, 1);
      expect(find.text('当前选用：primary.json'), findsOneWidget);

      await _tap(tester, '恢复最新备份');
      final gate = Completer<void>();
      api.restoreBarrier = gate.future;
      final before = api.fileReads;
      final confirm = find.text('确认恢复');
      await tester.tap(confirm);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(api.restoreWrites, 1);
      expect(api.backupReads, 2);
      expect(api.fileReads, before);
      expect(_action(tester, 'config-restore-confirm').onPressed, isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(_key('config-backups-panel'), findsOneWidget);

      gate.complete();
      await tester.pumpAndSettle();
      expect(api.fileReads, before + 1);
      expect(_key('config-backups-panel'), findsNothing);
      expect(find.text('当前选用：alternate.json'), findsOneWidget);
      expect(find.text('已恢复并选用 alternate.json，未重载核心。'), findsOneWidget);
      expect(changes, 1);
      expect(reloads, 0);
    },
  );

  testWidgets('changed backups and uncertain restore never silently retry', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _FakeConfigApi();
    await tester.pumpWidget(_host(api));
    await tester.pumpAndSettle();
    await _tap(tester, '配置文件与模式');
    await _tap(tester, '查看备份');
    expect(find.text('暂无配置备份。'), findsOneWidget);
    expect(_action(tester, 'config-restore-latest').onPressed, isNull);

    api.backupList = [_latestBackup];
    await _tap(tester, '刷新备份');
    await _tap(tester, '恢复最新备份');
    final newer = (
      fileName: 'primary.json.20261103.bak.json',
      configName: 'primary.json',
      sizeBytes: 160,
      createdAt: DateTime(2026, 11, 3),
    );
    api.backupList = [newer, _latestBackup];
    await _tap(tester, '确认恢复');
    expect(api.restoreWrites, 0);
    expect(find.text(newer.fileName), findsOneWidget);
    expect(find.textContaining('最新备份已变化，未执行恢复'), findsOneWidget);

    await _tap(tester, '恢复最新备份');
    expect(find.text('目标文件：primary.json'), findsOneWidget);
    api.restoreError = const ApiException('synthetic raw backup path');
    final before = api.fileReads;
    await _tap(tester, '确认恢复');
    expect(api.restoreWrites, 1);
    expect(api.fileReads, before + 1);
    expect(find.textContaining('未能确认恢复结果'), findsOneWidget);
    expect(find.textContaining('synthetic raw'), findsNothing);
    expect(_action(tester, 'config-restore-confirm').onPressed, isNull);
    await _tap(tester, '关闭');
    expect(api.restoreWrites, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'replacing the connection while checking the backup sends no restore',
    (tester) async {
      _setDesktopSize(tester);
      final original = _FakeConfigApi()..backupList = [_latestBackup];
      final other = _FakeConfigApi();
      await tester.pumpWidget(_host(original));
      await tester.pumpAndSettle();
      await _tap(tester, '配置文件与模式');
      await _tap(tester, '查看备份');
      await _tap(tester, '恢复最新备份');
      final gate = Completer<void>();
      original.backupReadBarrier = gate.future;
      await _tap(tester, '确认恢复');
      await tester.pumpWidget(_host(other));
      await tester.pumpAndSettle();
      gate.complete();
      await tester.pumpAndSettle();
      expect(_key('config-backups-panel'), findsNothing);
      expect(original.restoreWrites, 0);
      expect(other.restoreWrites, 0);
    },
  );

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
    expect(_action(tester, 'config-save').onPressed, isNull);
    expect(api.generatedPorts, isEmpty);
    expect(
      tester
          .widget<TextFormField>(_key('generation-mixed-listen'))
          .initialValue,
      '127.0.0.1',
    );
    expect(
      tester
          .widget<EditableText>(
            find.descendant(
              of: _key('generation-mixed-listen'),
              matching: find.byType(EditableText),
            ),
          )
          .readOnly,
      isTrue,
    );

    final port = find.byKey(const ValueKey('generation-mixed-port'));
    await tester.enterText(port, '70000');
    await _tap(tester, '生成完整配置');
    expect(find.textContaining('1–65535'), findsOneWidget);
    expect(api.generatedPorts, isEmpty);

    await tester.enterText(port, '8100');
    await _tapDropdown(tester, 'generation-outbound', 'proxy（策略）');
    final tun = find.byKey(const ValueKey('generation-tun-ipv4'));
    await tester.enterText(tun, 'fd00::1/126');
    await _tap(tester, '生成完整配置');
    expect(api.generatedPorts, isEmpty);
    expect(find.text('请输入相应地址族的 CIDR。'), findsOneWidget);
    await tester.enterText(tun, '198.18.0.1/30');
    await _tap(tester, '生成完整配置');
    expect(api.generatedPorts, [8100]);
    expect(api.generatedOutbounds, ['proxy']);
    expect(api.generatedTunIpv4, ['198.18.0.1/30']);
    expect(api.savedNames, isEmpty);
    expect(find.text('校验通过'), findsOneWidget);
    expect(find.text('模块化配置预览'), findsOneWidget);
    expect(
      find.descendant(
        of: _key('config-module-route.rules'),
        matching: find.text('3'),
      ),
      findsOneWidget,
    );
    expect(find.text('完整配置已生成并校验通过。'), findsOneWidget);
    expect(changes, 0);

    await tester.enterText(port, '8101');
    await tester.pumpAndSettle();
    expect(_action(tester, 'config-save').onPressed, isNull);
    expect(find.text('暂无配置预览'), findsOneWidget);
    expect(find.text('校验通过'), findsNothing);
    await _tap(tester, '生成完整配置');
    expect(api.generatedPorts, [8100, 8101]);

    await _tap(tester, '保存当前生成结果');
    final filename = find.byKey(const ValueKey('config-save-filename'));
    await tester.enterText(filename, '../outside.json');
    await _tap(tester, '保存');
    expect(find.textContaining('不含路径'), findsOneWidget);
    expect(api.savedNames, isEmpty);

    await tester.enterText(filename, 'CON.JSON');
    await _tap(tester, '保存');
    expect(find.textContaining('不能使用系统保留名'), findsOneWidget);
    expect(api.savedNames, isEmpty);

    await tester.enterText(filename, 'desktop');
    await _tap(tester, '保存');
    expect(api.savedNames, ['desktop.json']);
    await _tap(tester, '配置文件与模式');
    expect(find.text('当前选用：desktop.json'), findsOneWidget);
    expect(find.text('已保存并选用 desktop.json，未重载核心。'), findsOneWidget);
    expect(_action(tester, 'config-save').onPressed, isNull);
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
    await _tap(tester, '生成完整配置');
    await _tap(tester, '保存当前生成结果');
    final filename = find.byKey(const ValueKey('config-save-filename'));
    await tester.enterText(filename, 'PRIMARY.JSON');
    await tester.pumpAndSettle();
    expect(find.text('同名文件已存在。确认后将覆盖原文件。'), findsOneWidget);
    expect(find.text('保存'), findsNothing);
    expect(api.savedNames, isEmpty);

    await _tap(tester, '取消');
    expect(api.savedNames, isEmpty);
    expect(_action(tester, 'config-save').onPressed, isNotNull);
    await _tap(tester, '保存当前生成结果');
    await tester.enterText(filename, 'primary.json');
    await tester.pumpAndSettle();
    await _tap(tester, '覆盖并选用');
    expect(api.savedNames, ['primary.json']);
    expect(find.textContaining('未确认保存结果'), findsOneWidget);
    expect(find.textContaining(rawError), findsNothing);
    expect(_action(tester, 'config-save').onPressed, isNull);
    expect(_action(tester, 'config-save-submit').onPressed, isNull);
    expect(_key('config-save-panel'), findsOneWidget);

    api.saveError = null;
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_key('config-save-panel'), findsNothing);
    await _tap(tester, '生成完整配置');
    expect(api.generatedPorts, [7890, 7890]);
    await _tap(tester, '保存当前生成结果');
    expect(
      tester.widget<TextFormField>(filename).controller!.text,
      'primary.json',
    );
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
    await _tap(tester, '生成完整配置');
    await _tap(tester, '保存当前生成结果');
    await tester.enterText(
      find.byKey(const ValueKey('config-save-filename')),
      'new.json',
    );
    api.addFile('new.json');
    await _tap(tester, '保存');
    expect(api.savedNames, isEmpty);
    expect(find.text('同名文件已存在。确认后将覆盖原文件。'), findsOneWidget);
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
      await _tap(tester, '配置文件与模式');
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
    await _tap(tester, '配置文件与模式');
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
    await _tap(tester, '配置文件与模式');
    final select = find.byKey(const ValueKey('config-select:alternate.json'));
    await _reveal(tester, select);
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
    await _tap(tester, '生成完整配置');
    await _tap(tester, '保存当前生成结果');
    expect(find.text('保存为活动配置'), findsOneWidget);
    expect(find.byKey(const ValueKey('config-save-filename')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final (width, height, dark) in [
    (1920.0, 1014.0, false),
    (1440.0, 860.0, true),
    (1055.0, 850.0, false),
    (637.0, 790.0, true),
    (540.0, 720.0, false),
  ]) {
    testWidgets('deployed layout and save keyboard at ${width.round()} px', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = Size(width, height);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final api = _FakeConfigApi();
      await tester.pumpWidget(
        _host(
          api,
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          workspace: true,
        ),
      );
      await tester.pumpAndSettle();
      final params = tester.getRect(_key('config-parameters'));
      expect(params.left, width >= 1024 ? 252 : 16);
      // Ahem's fixed-width glyphs may wrap one hint at 1055 px; the real
      // Windows measurements use Segoe UI and are checked separately.
      expect(
        params.height,
        closeTo(width >= 640 ? 320 : 554, width == 1055 ? 16 : 5),
      );
      expect(params.top - tester.getBottomLeft(_key('config-save')).dy, 16);
      expect(tester.getSize(_key('config-generate')).height, 36);
      final outbound = tester.getRect(_key('generation-outbound'));
      final log = tester.getRect(_key('generation-log-level'));
      expect(outbound.top == log.top, width >= 640);
      expect(outbound.height, 34);
      expect(outbound.left == log.left, width < 640);

      Future<void> key(LogicalKeyboardKey button) async {
        await tester.sendKeyEvent(button);
        await tester.pumpAndSettle();
      }

      await _tap(tester, '生成完整配置');
      final first = tester.getRect(_key('config-module-log'));
      final second = tester.getRect(_key('config-module-inbounds'));
      expect(first.top == second.top, width >= 1280);
      expect(first.height, closeTo(73, 2));
      expect(_key('config-module-experimental'), findsOneWidget);
      if (width == 1440) {
        final toggle = _key('config-module-toggle-log');
        await _reveal(tester, toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        for (final module in ['log', 'inbounds']) {
          final card = tester.getRect(_key('config-module-$module'));
          final code = tester.getRect(_key('config-module-code-$module'));
          expect(code.bottom, lessThan(card.bottom));
          expect(code.top, greaterThan(card.top));
        }
        await tester.tap(toggle);
        await tester.pumpAndSettle();
      }

      await _tap(tester, '保存当前生成结果');
      expect(tester.getSize(_key('config-save-panel')).width, 420);
      final filename = tester.widget<EditableText>(
        find.descendant(
          of: _key('config-save-filename'),
          matching: find.byType(EditableText),
        ),
      );
      expect(filename.focusNode.hasFocus, isFalse);
      expect(filename.controller.text, 'primary.json');
      await key(LogicalKeyboardKey.tab);
      expect(filename.focusNode.hasFocus, isTrue);
      // Enter in the prefilled, existing filename must not overwrite it.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(api.savedNames, isEmpty);
      await key(LogicalKeyboardKey.escape);
      expect(_key('config-save-panel'), findsNothing);
      await key(LogicalKeyboardKey.enter);
      expect(_key('config-save-panel'), findsOneWidget);
      await key(LogicalKeyboardKey.escape);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'paired modules and final dialog show and copy sanitized details',
    (tester) async {
      _setDesktopSize(tester);
      final copied = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(_host(_FakeConfigApi()));
      await tester.pumpAndSettle();
      await _tap(tester, '生成完整配置');
      final log = _key('config-module-toggle-log');
      await _reveal(tester, log);
      await tester.tap(log);
      await tester.pumpAndSettle();
      expect(_key('config-module-copy-log'), findsOneWidget);
      expect(_key('config-module-copy-inbounds'), findsOneWidget);
      expect(_key('config-module-copy-outbounds'), findsNothing);
      expect(copied, isEmpty);
      await _reveal(tester, _key('config-module-copy-log'));
      await tester.tap(_key('config-module-copy-log'));
      await tester.pumpAndSettle();
      expect(copied.single, contains('"level": "info"'));
      expect(copied.single, isNot(contains('inbounds')));
      expect(_key('config-module-copy-inbounds'), findsOneWidget);

      final outbounds = _key('config-module-toggle-outbounds');
      await _reveal(tester, outbounds);
      await tester.tap(outbounds);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: _key('config-module-code-outbounds'),
          matching: find.textContaining('"server_port": 443'),
        ),
        findsOneWidget,
      );
      await _reveal(tester, _key('config-module-copy-outbounds'));
      await tester.tap(_key('config-module-copy-outbounds'));
      await tester.pumpAndSettle();
      expect(copied.last, contains('"server": "edge.fixture.invalid"'));
      expect(copied.last, contains('"password": "[REDACTED]"'));
      expect(copied.last, isNot(contains('synthetic-preview-password')));

      await _tap(tester, '预览最终配置文件');
      final panel = _key('config-preview-panel');
      expect(panel, findsOneWidget);
      expect(find.textContaining('不可作为 sing-box 配置使用'), findsOneWidget);
      await _tap(tester, '复制预览');
      expect(copied.last, contains('"route"'));
      expect(copied.last, contains('"domain_suffix"'));
      expect(copied.last, contains('"listen_port": 7890'));
      expect(copied.last, contains('"servers": ['));
      expect(copied.last, contains('"server": "edge.fixture.invalid"'));
      expect(copied.last, isNot(contains('synthetic-preview-password')));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(panel, findsOneWidget);
    },
  );

  testWidgets(
    'explains a missing node in the toast and preview, then clears it on retry',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(390, 820);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final api = _FakeConfigApi()
        ..generateError = const ApiException(
          'private fixture',
          statusCode: 409,
          code: 'NO_ENABLED_NODES',
        );
      await tester.pumpWidget(_host(api));
      await tester.pumpAndSettle();
      await _tap(tester, '生成完整配置');
      expect(find.textContaining('没有可用节点'), findsNWidgets(2));
      expect(find.textContaining('private fixture'), findsNothing);
      expect(find.textContaining('未能生成并通过校验'), findsNothing);
      expect(_action(tester, 'config-save').onPressed, isNull);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.textContaining('没有可用节点'), findsOneWidget);
      api.generateError = null;
      await _tap(tester, '生成完整配置');
      expect(find.textContaining('没有可用节点'), findsNothing);
      expect(_action(tester, 'config-save').onPressed, isNotNull);
    },
  );

  testWidgets('uses the generic failure only for an unrecognized cause', (
    tester,
  ) async {
    final api = _FakeConfigApi()
      ..generateError = const ApiException('private fixture', statusCode: 500);
    await tester.pumpWidget(_host(api));
    await tester.pumpAndSettle();
    await _tap(tester, '生成完整配置');
    expect(find.textContaining('未能生成并通过校验'), findsNWidgets(2));
    expect(find.textContaining('private fixture'), findsNothing);
  });

  testWidgets('shows the failing field and advice in both English messages', (
    tester,
  ) async {
    _setDesktopSize(tester);
    initializeDesktopLanguage(const [Locale('en')]);
    addTearDown(() => initializeDesktopLanguage(const [Locale('zh')]));
    final api = _FakeConfigApi()
      ..generateError = ConfigValidationException(
        diagnostic: 'outbounds[3].type: unknown outbound type: private fixture',
      );
    await tester.pumpWidget(_host(api, workspace: true));
    await tester.pumpAndSettle();
    await tester.tap(_key('config-generate'));
    await tester.pumpAndSettle();
    expect(find.textContaining('outbounds[3].type'), findsNWidgets(2));
    expect(find.textContaining('Check the node type'), findsNWidgets(2));
    expect(find.textContaining('private fixture'), findsNothing);
    expect(_action(tester, 'config-save').onPressed, isNull);
  });

  testWidgets('exposes a safe validation failure and prevents a stale save', (
    tester,
  ) async {
    final api = _FakeConfigApi();
    await tester.pumpWidget(_host(api));
    await tester.pumpAndSettle();
    await _tap(tester, '生成完整配置');
    expect(_action(tester, 'config-save').onPressed, isNotNull);
    api.generateError = ConfigValidationException();
    await _tap(tester, '生成完整配置');
    expect(find.text('校验失败'), findsOneWidget);
    expect(find.textContaining('未通过 sing-box 校验'), findsNWidgets(2));
    expect(find.textContaining('未能生成并通过校验'), findsNothing);
    expect(_action(tester, 'config-save').onPressed, isNull);
    expect(find.text('预览最终配置文件'), findsNothing);
  });

  testWidgets(
    'saving is single-flight and an open dialog cannot cross connections',
    (tester) async {
      _setDesktopSize(tester);
      final gate = Completer<void>();
      final current = _FakeConfigApi()..saveBarrier = gate.future;
      await tester.pumpWidget(_host(current));
      await tester.pumpAndSettle();
      await _tap(tester, '生成完整配置');
      await _tap(tester, '保存当前生成结果');
      final filename = _key('config-save-filename');
      await tester.enterText(filename, 'preview');
      await _tap(tester, '保存');
      expect(_action(tester, 'config-save-submit').onPressed, isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(_key('config-save-panel'), findsOneWidget);
      expect(current.savedNames, ['preview.json']);
      gate.complete();
      await tester.pumpAndSettle();
      expect(_key('config-save-panel'), findsNothing);

      await _tap(tester, '生成完整配置');
      await _tap(tester, '保存当前生成结果');
      final other = _FakeConfigApi();
      await tester.pumpWidget(_host(other));
      await tester.pumpAndSettle();
      expect(_key('config-save-panel'), findsNothing);
      expect(other.savedNames, isEmpty);
      expect(current.savedNames, ['preview.json']);
    },
  );
}

Widget _host(
  DesktopConfigApi api, {
  bool coreStopped = true,
  int refreshRevision = 0,
  VoidCallback? onReload,
  VoidCallback? onChanged,
  ThemeMode themeMode = ThemeMode.light,
  double textScale = 1,
  bool workspace = false,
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
          child: Builder(
            builder: (context) => Padding(
              padding: EdgeInsets.only(
                top: workspace ? 62 : 0,
                left: workspace && MediaQuery.sizeOf(context).width >= 1024
                    ? 224
                    : 0,
              ),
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
  await tester.pump();
  final target = find.text(text);
  await _reveal(tester, target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _reveal(WidgetTester tester, Finder find) async {
  await Scrollable.ensureVisible(tester.element(find), alignment: .5);
  await tester.pumpAndSettle();
}

Finder _key(String value) => find.byKey(ValueKey(value));

AckwrapActionButton _action(WidgetTester tester, String key) =>
    tester.widget(_key(key));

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

final _latestBackup = (
  fileName: 'alternate.json.20261102.bak.json',
  configName: 'alternate.json',
  sizeBytes: 123,
  createdAt: DateTime(2026, 11, 2, 12, 34),
);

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
  Object? generateError;
  Future<void>? selectBarrier;
  Future<void>? saveBarrier;
  int backups = 0;
  int fileReads = 0;
  int backupReads = 0;
  int restoreWrites = 0;
  List<DesktopConfigBackup> backupList = [];
  Future<void>? backupReadBarrier;
  Future<void>? restoreBarrier;
  Object? restoreError;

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
  Future<ConfigGenerationPreview> generateConfiguration({
    int? mixedPort,
    String? outbound,
    String? logLevel,
    String? tunIpv4,
    String? tunIpv6,
  }) async {
    generatedPorts.add(mixedPort);
    generatedOutbounds.add(outbound);
    generatedTunIpv4.add(tunIpv4);
    if (generateError case final error?) throw error;
    return ConfigGenerationPreview({
      'log': {'level': ?logLevel, 'timestamp': true},
      'inbounds': [
        {'type': 'mixed', 'listen': '127.0.0.1', 'listen_port': mixedPort},
      ],
      'outbounds': [
        {
          'tag': 'fixture-node',
          'server': 'edge.fixture.invalid',
          'server_port': 443,
          'password': 'synthetic-preview-password',
        },
      ],
      'route': {
        'rules': [
          {
            'domain_suffix': ['fixture.invalid'],
            'outbound': 'proxy',
          },
          {'network': 'udp', 'outbound': 'direct'},
          {'action': 'sniff'},
        ],
        'final': 'proxy',
      },
      'dns': {
        'servers': [
          {'tag': 'dns-fixture', 'type': 'local'},
          {'tag': 'dns-system', 'type': 'local'},
        ],
        'rules': [
          {
            'domain': ['fixture.invalid'],
            'server': 'dns-fixture',
          },
        ],
      },
    });
  }

  @override
  Future<void> saveGeneratedConfig(String name) async {
    savedNames.add(name);
    await saveBarrier;
    if (saveError case final error?) throw error;
    if (!_fileNames.contains(name)) _fileNames.add(name);
    _selected = name;
  }

  @override
  Future<void> backupConfig() async => backups++;

  @override
  Future<void> generateDefaultConfig() async => addFile('config.json');

  @override
  Future<List<DesktopConfigBackup>> listConfigBackups() async {
    backupReads++;
    await backupReadBarrier;
    return backupList;
  }

  @override
  Future<void> restoreLatestConfigBackup() async {
    restoreWrites++;
    await restoreBarrier;
    if (restoreError case final error?) throw error;
    _selected = backupList.first.configName;
  }
}
