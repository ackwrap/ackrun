import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/desktop_app.dart';
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_desktop/ssh_sessions_api.dart';
import 'package:ackwrap_desktop/ssh_workbench_window.dart';
import 'package:ackwrap_desktop/ui/ssh_monitor_bar.dart';
import 'package:ackwrap_desktop/ui/window_title_bar.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

class _MonitorSession extends Fake implements SshSession {}

class _MonitorApi extends Fake implements SshSessionsApi {
  int reads = 0;

  @override
  Future<SshMonitorSnapshot> monitor(SshSession session) async {
    reads++;
    throw const FormatException();
  }
}

class _Visibility extends ValueNotifier<bool> {
  _Visibility() : super(false);

  bool get observed => hasListeners;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  testWidgets('SSH monitor releases replaced visibility listeners', (tester) async {
    final api = _MonitorApi();
    final session = _MonitorSession();
    final first = _Visibility();
    final second = _Visibility();
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    Widget bar(_Visibility source) => MaterialApp(
      theme: ackwrapTheme(Brightness.dark),
      home: Scaffold(
        body: SshMonitorBar(
          hostName: 'fixture',
          status: 'connected',
          statusColor: Colors.green,
          sessions: api,
          session: session,
          onReconnect: null,
          showReconnect: false,
          windowVisible: source,
        ),
      ),
    );
    await tester.pumpWidget(bar(first));
    expect(first.observed, isTrue);
    await tester.pumpWidget(bar(second));
    expect(first.observed, isFalse);
    expect(second.observed, isTrue);
    first.value = true;
    await tester.pump();
    expect(api.reads, 0);
    second.value = true;
    await tester.pump();
    expect(api.reads, 1);
    await tester.pumpWidget(const SizedBox());
    expect(second.observed, isFalse);
    await tester.pump(const Duration(seconds: 10));
    expect(api.reads, 1);
  });

  testWidgets(
    'narrow advanced drawer and node entry create, copy, edit and delete',
    (tester) async {
      await _withApp(tester, const Size(420, 840), (fixture) async {
        String? copied;
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );

        expect(find.byKey(const ValueKey('mobile-tab-0')), findsNothing);
        await _tap(tester, find.byTooltip('展开导航'));
        expect(_key('desktop-nav-aiWorkbench'), findsOneWidget);
        await _tap(tester, _key('desktop-nav-advanced'));
        expect(_key('desktop-nav-sshHosts'), findsOneWidget);
        await _tap(tester, _key('desktop-nav-nodeEntries'));
        await _wait(tester, find.textContaining('暂无节点入口'));
        expect(find.byKey(const ValueKey('node-entries-page')), findsOneWidget);

        await _action(tester, '添加入口');
        await _enter(tester, '入口名称', '测试入口');
        await _action(tester, '选择目标节点');
        await _wait(tester, find.text('示例节点'));
        await _tap(tester, find.text('示例节点'));
        await _enter(tester, '监听地址', '0.0.0.0');
        await _action(tester, '保存');
        expect(find.textContaining('非环回监听必须启用认证'), findsOneWidget);
        expect(fixture.mutations, isEmpty);
        await _enter(tester, '监听地址', '127.0.0.1');
        await _enter(tester, '入口用户名', 'fixture-user');
        await _enter(tester, '入口密码', 'fixture-password');
        expect(tester.widget<TextField>(_field('入口密码')).obscureText, isTrue);
        await _action(tester, '保存');
        await _wait(tester, find.text('节点入口已创建。'));
        await _wait(tester, find.byTooltip('复制链接'));
        expect(fixture.mutations.single.body['subscription_id'], 9);
        expect(fixture.mutations.single.body['node_uid'], _Fixture.nodeUid);
        expect(fixture.listReads, greaterThanOrEqualTo(2));
        expect(fixture.enabledNodesOnly, isTrue);

        await _tap(tester, find.byTooltip('复制链接'));
        await _wait(tester, find.text('代理链接已复制。'));
        expect(copied == _Fixture.share, isTrue);
        expect(find.text(_Fixture.share), findsNothing);

        await _tap(tester, find.byTooltip('编辑入口'));
        expect(
          tester.widget<TextField>(_field('入口密码')).controller!.text,
          isEmpty,
        );
        await _enter(tester, 'Mixed 端口', '19081');
        await _action(tester, '保存');
        await _wait(tester, find.text('节点入口已更新。'));
        await _wait(tester, find.textContaining('19081'));
        expect(fixture.mutations.last.body.containsKey('password'), isFalse);

        await _tap(tester, find.byTooltip('删除入口'));
        await _action(tester, '取消');
        expect(fixture.mutations, hasLength(2));
        await _tap(tester, find.byTooltip('删除入口'));
        await _action(tester, '删除');
        await _wait(tester, find.textContaining('暂无节点入口'));
        expect(fixture.mutations.map((item) => item.method), [
          'POST',
          'PUT',
          'DELETE',
        ]);
      });
    },
  );

  testWidgets(
    'SSH credentials, hidden address, test, trust and key rotation use loopback',
    (tester) async {
      await _withApp(tester, const Size(1360, 900), (fixture) async {
        fixture._saveEntry({
          'name': '可用节点入口',
          'subscription_id': 9,
          'node_uid': _Fixture.nodeUid,
          'inbound_type': 'mixed',
          'listen': '127.0.0.1',
          'listen_port': 18081,
          'username': '',
          'enabled': true,
        });
        await _tap(tester, find.byTooltip('收起侧栏'));
        await _tap(tester, _key('desktop-nav-advanced'));
        await _tap(tester, _key('desktop-nav-sshHosts'));
        await _wait(tester, find.textContaining('暂无 SSH 主机。'));
        expect(fixture.mutations, isEmpty);

        await _action(tester, '新增主机');
        await _enter(tester, '凭据名称', '测试凭据');
        await _enter(tester, 'SSH 密码', 'fixture-password');
        await _action(tester, '保存');

        await _wait(tester, _field('主机名称'));
        await _enter(tester, '主机名称', '测试主机');
        await _enter(tester, '主机地址', 'fixture.invalid');
        await _enter(tester, 'SSH 用户名', 'fixture-user');
        await _tap(tester, find.bySubtype<FormField<bool>>());
        await _tap(tester, find.text('通过节点入口').hitTestable());
        final entryField = find.byWidgetPredicate(
          (widget) =>
              widget is AckwrapSelect<int> &&
              widget.label == '节点入口' &&
              widget.items.any((item) => item.value == 1),
        );
        await _wait(tester, entryField);
        final entry = find.descendant(
          of: entryField,
          matching: find.bySubtype<FormField<int>>(),
        );
        await _tap(tester, entry);
        await _tap(tester, find.text('可用节点入口').hitTestable());
        await _action(tester, '保存');
        await _wait(tester, find.text('fixture-user@fixture.invalid:22'));
        expect(find.text('最近检查'), findsOneWidget);
        expect(fixture.mutations.last.body['connection_mode'], 'node_exposure');
        expect(fixture.mutations.last.body['node_exposure_id'], 1);

        await _action(tester, '隐藏 IP');
        await _wait(tester, find.text('地址已隐藏'));
        expect(find.textContaining('fixture.invalid'), findsNothing);
        await _tap(tester, find.byTooltip('编辑 SSH 主机'));
        final addressField = tester.widget<TextField>(_field('主机地址'));
        expect(addressField.enabled, isFalse);
        expect(addressField.controller!.text, isEmpty);
        await _enter(tester, '主机名称', '隐藏地址的测试主机');
        await _action(tester, '保存');
        await _wait(tester, find.widgetWithText(AckwrapTableText, '隐藏地址的测试主机'));
        expect(fixture.mutations.last.body['keep_host_address'], isTrue);
        expect(fixture.mutations.last.body['host'], '');

        await _tap(tester, find.byTooltip('测试 SSH 连接'));
        await _wait(tester, find.text('首次信任主机指纹'));
        expect(find.text(_Fixture.firstFingerprint), findsOneWidget);
        expect(find.textContaining(_Fixture.privateError), findsNothing);
        await _action(tester, '取消');
        await _wait(tester, find.text('待确认指纹'));
        expect(fixture.trustRequests, isEmpty);

        await _tap(tester, find.byTooltip('测试 SSH 连接'));
        await _wait(tester, find.text('首次信任主机指纹'));
        await _action(tester, '确认信任');
        await _wait(tester, find.byTooltip('查看主机指纹'));
        expect(fixture.trustRequests, ['trust']);
        await _tap(tester, find.byTooltip('测试 SSH 连接'));
        await _wait(tester, find.text('可用 · 19 ms'));

        fixture.observed = _Fixture.secondFingerprint;
        await _tap(tester, find.byTooltip('测试 SSH 连接'));
        await _wait(tester, find.text('主机指纹已变化'));
        expect(find.text(_Fixture.firstFingerprint), findsOneWidget);
        expect(find.text(_Fixture.secondFingerprint), findsOneWidget);
        await _action(tester, '确认轮换');
        await _wait(tester, find.text('主机指纹已轮换，请重新测试。'));
        await _wait(tester, find.byTooltip('查看主机指纹'));
        expect(fixture.trustRequests, ['trust', 'rotate']);

        await _tap(tester, find.byTooltip('查看主机指纹'));
        await _wait(tester, find.text('已信任的主机指纹'));
        expect(find.text(_Fixture.secondFingerprint), findsOneWidget);
        await _action(tester, '移除信任');
        await _wait(tester, find.text('主机指纹信任已移除。'));
        await _wait(tester, find.text('未测试'));
        expect(fixture.trusted, isNull);

        await _tap(tester, _key('ssh-tab-credentials'));
        expect(find.text('更新时间'), findsOneWidget);
        expect(find.text('隐藏地址的测试主机'), findsNothing);
        await _tap(tester, find.byTooltip('删除凭据'));
        await _action(tester, '删除');
        await _wait(tester, find.textContaining('仍被 SSH 主机使用，无法删除'));
        expect(find.textContaining(_Fixture.privateError), findsNothing);
        await _action(tester, '取消');
      });
    },
  );

  testWidgets('SSH password reveal is explicit and confined to its dialog', (
    tester,
  ) async {
    await _withApp(tester, const Size(1360, 900), (fixture) async {
      fixture.credential = {
        'id': 3,
        'name': '测试密码凭据',
        'auth_type': 'password',
        'has_secret': true,
      };
      fixture.extraCredentials.add({
        'id': 8,
        'name': '测试私钥凭据',
        'auth_type': 'private_key',
        'has_secret': true,
      });
      fixture.failPasswordReveal = true;
      await _tap(tester, _key('desktop-nav-advanced'));
      await _tap(tester, _key('desktop-nav-sshHosts'));
      await _tap(tester, _key('ssh-tab-credentials'));
      await _wait(tester, find.text('测试私钥凭据'));
      final button = find.widgetWithText(AckwrapActionButton, '查看密码');
      final password = find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText && widget.data == _Fixture.savedPassword,
      );
      expect(button, findsOneWidget); // The private key has no reveal action.
      expect(password, findsNothing);
      expect(fixture.mutations, isEmpty);

      await _tap(tester, button);
      await _wait(tester, find.text('读取密码失败，请关闭后重试。'));
      expect(find.textContaining(_Fixture.privateError), findsNothing);
      await _action(tester, '关闭');

      tester.view.physicalSize = const Size(420, 840);
      await tester.pump();
      await _wait(tester, find.byType(AckwrapMobileTable));
      expect(find.byType(AckwrapTableCard), findsNothing);
      expect(button, findsOneWidget);
      fixture.failPasswordReveal = false;
      await _tap(tester, button);
      await _wait(tester, password);
      await _action(tester, '关闭');
      expect(password, findsNothing);
      expect(fixture.mutations.map((call) => call.path), [
        '${_Fixture.sshPath}/credentials/3/reveal-password',
        '${_Fixture.sshPath}/credentials/3/reveal-password',
      ]);
      expect(fixture.mutations.every((call) => call.body.isEmpty), isTrue);
    });
  });

  testWidgets('testing an SSH host keeps its row in view and selected', (
    tester,
  ) async {
    await _withApp(tester, const Size(1360, 800), (fixture) async {
      fixture.seedHosts();
      fixture.trusted = _Fixture.firstFingerprint;
      for (var id = 6; id <= 35; id++) {
        fixture.extraHosts.add({...fixture.host!, 'id': id, 'name': 'lab-$id'});
      }
      await _tap(tester, _key('desktop-nav-advanced'));
      await _tap(tester, _key('desktop-nav-sshHosts'));
      final selected = _key('ssh-host-select-4');
      await _tap(tester, selected);
      final test = find.byTooltip('测试 SSH 连接').last;
      final before = tester.getCenter(test).dy;
      expect(test.hitTestable(), findsOneWidget);
      await tester.tap(test);
      await _wait(tester, find.text('可用 · 19 ms'));
      expect(find.text('可用 · 19 ms'), findsOneWidget);
      expect(tester.getCenter(test).dy, closeTo(before, 1));
      expect(tester.widget<Checkbox>(selected).value, isTrue);

      tester.view.physicalSize = const Size(420, 840);
      await tester.pumpAndSettle();
      await _tap(tester, find.byType(AckwrapMobileChevron).last);
      await tester.ensureVisible(test);
      await tester.pumpAndSettle();
      final narrowBefore = tester.getCenter(test).dy;
      fixture.latency = 42;
      await tester.tap(test);
      await _wait(tester, find.text('可用 · 42 ms'));
      expect(tester.getCenter(test).dy, closeTo(narrowBefore, 1));
      expect(tester.widget<Checkbox>(selected).value, isTrue);
    });
  });

  testWidgets(
    'SSH host table keeps details on one line and adapts to narrow windows',
    (tester) async {
      const wide = Size(1360, 900);
      await _withApp(tester, wide, (fixture) async {
        fixture.seedHosts();
        fixture.extraHosts.clear();
        fixture.host!['name'] = 'lab';
        fixture.host!['credential_name'] = 'key';
        fixture.hide = true;
        fixture.trusted = _Fixture.firstFingerprint;
        fixture.status = 'available';
        fixture.latency = 937;

        await _tap(tester, _key('desktop-nav-advanced'));
        await _tap(tester, _key('desktop-nav-sshHosts'));
        const latency = '可用 · 937 ms';
        await _wait(tester, find.text(latency));
        final table = find.byType(AckwrapTable);
        tester.view.physicalSize = Size(
          wide.width - tester.getSize(table).width + 940,
          wide.height,
        );
        await tester.pump();
        expect(find.byType(AckwrapTableCard), findsNothing);
        expect(
          tester.getCenter(find.text('lab')).dy,
          closeTo(tester.getCenter(find.text('地址已隐藏')).dy, 2),
        );
        expect(
          tester.getCenter(find.text('key')).dy,
          closeTo(tester.getCenter(find.text('指纹已信任')).dy, 2),
        );
        final status = tester.renderObject<RenderParagraph>(find.text(latency));
        expect(status.maxLines, 1);

        // The test font is wider than Segoe UI for button labels like "Shell".
        tester.view.physicalSize = wide;
        await tester.pump();
        expect(
          tester.getCenter(find.text('测试')).dy,
          closeTo(tester.getCenter(find.byTooltip('删除 SSH 主机')).dy, 2),
        );

        tester.view.physicalSize = const Size(700, 900);
        await tester.pump();
        expect(find.byType(AckwrapTableCard), findsOneWidget);
        expect(find.text(latency), findsOneWidget);
        expect(find.byTooltip('删除 SSH 主机').hitTestable(), findsOneWidget);
      });
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets('bulk share and narrow import keep secrets within the dialog', (
    tester,
  ) async {
    await _withApp(tester, const Size(1360, 900), (fixture) async {
      fixture.seedHosts();
      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await _tap(tester, _key('desktop-nav-advanced'));
      await _tap(tester, _key('desktop-nav-sshHosts'));
      await _tap(
        tester,
        find.byWidgetPredicate(
          (widget) =>
              widget is Checkbox && widget.semanticLabel == '选择全部显示的 SSH 主机',
        ),
      );
      await _action(tester, '分享选中（2）');
      await _enter(tester, '分享密码', _Fixture.sharePassword);
      await _enter(tester, '确认分享密码', _Fixture.sharePassword);
      await _action(tester, '生成分享码');
      await _wait(tester, find.text('分享码已生成，可以复制。'));
      expect(
        fixture.mutations.single.body['host_ids'],
        unorderedEquals([4, 5]),
      );
      expect(copied, isNull);
      await _action(tester, '复制分享码');
      await _wait(tester, find.text('加密分享码已复制。'));
      expect(copied == _Fixture.sshShare, isTrue);
      expect(find.text(_Fixture.sshShare), findsNothing);
      await _action(tester, '关闭');

      tester.view.physicalSize = const Size(420, 840);
      await tester.pumpAndSettle();
      expect(find.byType(AckwrapMobileTable), findsOneWidget);
      expect(find.byType(AckwrapTableCard), findsNothing);
      await _action(tester, '导入主机');
      await tester.enterText(_key('ssh-import-code'), _Fixture.sshShare);
      await _enter(tester, '分享密码', 'incorrect-fixture-password');
      await _action(tester, '解密并导入');
      await _wait(tester, find.text('无法解密分享码，请核对分享码和密码。'));
      expect(find.textContaining(_Fixture.privateError), findsNothing);
      await _enter(tester, '分享密码', _Fixture.sharePassword);
      await _action(tester, '解密并导入');
      await _wait(tester, find.textContaining('其中 1 台已改为直连。'));
      await _wait(tester, find.text('导入的测试主机'));
      expect(find.text('分享选中（2）'), findsNothing);

      fixture.loseImportResponse = true;
      await _action(tester, '导入主机');
      await tester.enterText(_key('ssh-import-code'), _Fixture.sshShare);
      await _enter(tester, '分享密码', _Fixture.sharePassword);
      await _action(tester, '解密并导入');
      await _wait(tester, find.textContaining('无法确认导入结果'));
      final submit = tester.widget<AckwrapActionButton>(
        find.widgetWithText(AckwrapActionButton, '解密并导入'),
      );
      expect(submit.onPressed, isNull);
      await _action(tester, '关闭');
      await _wait(tester, find.text('回执丢失的测试主机'));
      expect(
        fixture.mutations.where((call) => call.path.endsWith('/import')),
        hasLength(3),
      );
    });
  });

  testWidgets('narrow SSH MCP tab uses its own endpoint and one-time token', (
    tester,
  ) async {
    await _withApp(tester, const Size(420, 840), (fixture) async {
      await _tap(tester, find.byTooltip('展开导航'));
      await _tap(tester, _key('desktop-nav-advanced'));
      await _tap(tester, _key('desktop-nav-sshHosts'));
      await _tap(tester, _key('ssh-tab-mcp'));
      await _wait(tester, _key('mcp-address'));
      expect(fixture.mcpReads, 1);
      final address = tester.widget<TextField>(_key('mcp-address'));
      expect(Uri.parse(address.controller!.text).path, '/mcp/ssh');
      Finder checkbox(String name) =>
          find.descendant(of: _key(name), matching: find.byType(Checkbox));
      await _tap(tester, checkbox('mcp-enabled'));
      await _tap(tester, checkbox('mcp-local-enabled'));
      await tester.enterText(_key('mcp-local-name'), '测试本机');
      expect(fixture.mutations, isEmpty);
      await _tap(tester, _key('mcp-save'));
      await _wait(tester, _key('mcp-token'));
      expect(tester.widget<TextField>(_key('mcp-token')).obscureText, isTrue);
      expect(fixture.mutations.single.path, '${_Fixture.sshPath}/mcp/settings');
      expect(fixture.mutations.single.body, {
        'enabled': true,
        'generate_token': true,
        'local_enabled': true,
        'local_name': '测试本机',
      });
      await _tap(tester, _key('mcp-details'));
      final preview = tester.widget<Text>(_key('mcp-preview')).data!;
      expect(
        preview.contains('ackwrap-ssh') && preview.contains('<MCP_TOKEN>'),
        isTrue,
      );
      expect(preview.contains(_Fixture.mcpToken), isFalse);
      await _tap(tester, _key('mcp-issue'));
      await _wait(tester, find.text('更换 MCP Token？'));
      await _action(tester, '取消');
      expect(fixture.mutations, hasLength(1));
      await _tap(tester, _key('ssh-tab-hosts'));
      await _tap(tester, _key('ssh-tab-mcp'));
      await _wait(tester, _key('mcp-address'));
      expect(find.byKey(const ValueKey('mcp-token')), findsNothing);
      expect(fixture.mcpReads, 3);
    });
  });

  testWidgets('quick Shell confirms the key and closes each terminal session', (
    tester,
  ) async {
    await _withApp(tester, const Size(1360, 900), (fixture) async {
      fixture.seedHosts();
      fixture.extraHosts.clear();
      fixture.terminalEnabled = true;
      await _tap(tester, _key('desktop-nav-advanced'));
      await _tap(tester, _key('desktop-nav-sshHosts'));
      await _action(tester, '终端');
      await _tap(tester, find.text('核对主机指纹'));
      expect(find.text(_Fixture.firstFingerprint), findsOneWidget);
      expect(find.textContaining(_Fixture.privateError), findsNothing);
      await _action(tester, '确认信任');
      await _wait(tester, find.text('主机指纹已确认，可重连。'));
      expect(fixture.openedSessions, 0);
      await _tap(tester, find.byTooltip('重连'));
      await _wait(tester, find.text('终端已连接'));
      final view = find.byType(TerminalView);
      final terminal = tester.widget<TerminalView>(view).terminal;
      await _until(tester, () => terminal.buffer.getText().contains('示例终端'));
      expect(
        terminal.buffer.getText().contains('other-session-output'),
        isFalse,
      );
      expect(terminal.buffer.getText().contains('\uFFFD'), isFalse);
      expect(find.text('SFTP 文件'), findsNothing);
      await tester.tap(view);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF, character: 'f');
      await tester.sendKeyEvent(LogicalKeyboardKey.space, character: ' ');
      expect(tester.testTextInput.hasAnyClients, isTrue);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '示',
          selection: TextSelection.collapsed(offset: 1),
          composing: TextRange(start: 0, end: 1),
        ),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyX, character: 'x');
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '示例',
          selection: TextSelection.collapsed(offset: 2),
        ),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _until(tester, () => fixture.sessionInputs.length >= 5);
      expect(fixture.sessionInputs, ['f', ' ', '示例', '\x1b', '\r']);
      expect(find.text('快速 Shell'), findsOneWidget);
      await _wait(tester, find.text('fixture-linux'));
      final theme = tester.widget<TerminalView>(view).theme;
      expect(theme.background.computeLuminance(), greaterThan(.8));

      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        switch (call.method) {
          case 'Clipboard.getData':
            return {'text': 'synthetic paste'};
          case 'Clipboard.setData':
            copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await _rightClick(tester, view);
      final copy = find.widgetWithText(MenuItemButton, '复制');
      expect(tester.widget<MenuItemButton>(copy).onPressed, isNull);
      await _tap(tester, find.widgetWithText(MenuItemButton, '全选'));
      await _rightClick(tester, view);
      await _tap(tester, copy);
      expect(copied, contains('示例终端'));
      terminal.write('\x1b[?2004h');
      await _rightClick(tester, view);
      await _tap(tester, find.widgetWithText(MenuItemButton, '粘贴'));
      await _until(tester, () => fixture.sessionInputs.length == 6);
      expect(fixture.sessionInputs.last, '\x1b[200~synthetic paste\x1b[201~');
      terminal.write(
        '\r\n'
        '${List.filled(terminal.viewHeight + 5, 'old output\r\n').join()}'
        '\x1b[32mfixture> \x1b[0mpending\x1b[2D',
      );
      await tester.pump();
      expect(terminal.buffer.scrollBack, greaterThan(0));
      final cursorColumn = terminal.buffer.cursorX;
      final promptColor = terminal.buffer.currentLine.getForeground(0);
      final terminalView = tester.widget<TerminalView>(view);
      terminalView.scrollController!.jumpTo(0);
      await tester.pump();
      await _rightClick(tester, view);
      await _tap(tester, find.widgetWithText(MenuItemButton, '清屏'));
      expect(terminal.buffer.scrollBack, 0);
      expect(terminal.buffer.cursorY, 0);
      expect(terminal.buffer.cursorX, cursorColumn);
      expect(terminal.buffer.lines[0].getText(), 'fixture> pending');
      expect(terminal.buffer.lines[0].getForeground(0), promptColor);
      expect(terminal.buffer.getText(), isNot(contains('old output')));
      expect(terminalView.scrollController!.offset, 0);
      expect(fixture.sessionInputs, hasLength(6));
      await _rightClick(tester, view);
      expect(copy, findsOneWidget);
      final click = await tester.startGesture(
        tester.getBottomRight(view) - const Offset(24, 24),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      final openOnPointerDown = copy.evaluate().isNotEmpty;
      await click.up();
      expect(openOnPointerDown, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyQ, character: 'q');
      await _until(tester, () => fixture.sessionInputs.length >= 7);
      expect(fixture.sessionInputs.skip(6), ['q']);
      terminal.write('q'); // The synthetic remote's next echo.
      expect(
        terminal.buffer.lines[0].getCodePoint(cursorColumn),
        'q'.codeUnitAt(0),
      );

      final initialSize = fixture.terminalSizes.last;
      tester.view.physicalSize = const Size(620, 570);
      await _until(
        tester,
        () => fixture.terminalSizes.last.$1 < initialSize.$1,
      );
      await _tap(tester, find.byTooltip('重连'));
      await _until(
        tester,
        () => fixture.openedSessions == 2 && fixture.closedSessions == 1,
      );
      await _wait(tester, find.text('终端已连接'));
      await _tap(tester, find.byTooltip('关闭 Shell'));
      await _until(tester, () => fixture.closedSessions == 2);
      expect(find.byType(TerminalView), findsNothing);
      expect(fixture.fileReads, 0);
    });
  });

  testWidgets('terminal selection follows text after remote and local clear', (
    tester,
  ) async {
    await _withApp(tester, const Size(1360, 900), (fixture) async {
      fixture.seedHosts();
      fixture.extraHosts.clear();
      fixture.terminalEnabled = true;
      fixture.trusted = _Fixture.firstFingerprint;
      await _tap(tester, _key('desktop-nav-advanced'));
      await _tap(tester, _key('desktop-nav-sshHosts'));
      await _action(tester, '终端');
      await _wait(tester, find.text('终端已连接'));

      final finder = find.byType(TerminalView);
      final view = tester.widget<TerminalView>(finder);
      final terminal = view.terminal;
      final controller = view.controller!;
      final render = tester.state<TerminalViewState>(finder).renderTerminal;
      final alpha = view.theme.selection.a;
      expect(alpha, greaterThan(0));
      expect(alpha, lessThan(1));

      terminal.write(
        '\r\n${List.filled(terminal.viewHeight + 8, 'history\r\n').join()}',
      );
      await tester.pump();
      expect(terminal.buffer.scrollBack, greaterThan(0));
      terminal.write('\x1b[H\x1b[2J\x1b[3Jfirst hello\r\n第二 abcd\r\n\r\nlast');
      await tester.pump();
      expect(terminal.buffer.scrollBack, 0);

      Future<void> drag(CellOffset from, CellOffset to) async {
        Offset center(CellOffset cell) => render.localToGlobal(
          render.getOffset(cell) + render.cellSize.center(Offset.zero),
        );
        final start = center(from);
        final end = center(to);
        final gesture = await tester.startGesture(
          start,
          kind: PointerDeviceKind.mouse,
        );
        await gesture.moveTo(Offset.lerp(start, end, .5)!);
        await tester.pump();
        await gesture.moveTo(end);
        await gesture.up();
        await tester.pump();
      }

      await drag(const CellOffset(2, 7), const CellOffset(28, 13));
      expect(controller.selection, isNull);
      for (final reversed in [false, true]) {
        const from = CellOffset(6, 0);
        const to = CellOffset(1, 1); // The second half of 第.
        await drag(reversed ? to : from, reversed ? from : to);
        final range = controller.selection!;
        expect(terminal.buffer.getText(range), 'hello\n第');
        expect(
          range.toSegments().map(
            (segment) => (segment.line, segment.start, segment.end),
          ),
          [(0, 6, 11), (1, 0, 2)],
        );
      }
      await drag(const CellOffset(6, 0), const CellOffset(28, 13));
      expect(
        terminal.buffer.getText(controller.selection),
        'hello\n第二 abcd\n\nlast',
      );
      expect(controller.selection!.end, const CellOffset(4, 3));
      await _rightClick(tester, finder);
      await _tap(tester, find.widgetWithText(MenuItemButton, '全选'));
      expect(
        terminal.buffer.getText(controller.selection),
        'first hello\n第二 abcd\n\nlast',
      );

      final wrapped = 'w' * terminal.viewWidth;
      terminal.write('\r\n$wrapped续行\x1b[1A');
      await tester.pump();
      await _rightClick(tester, finder);
      await _tap(tester, find.widgetWithText(MenuItemButton, '清屏'));
      expect(controller.selection, isNull);
      expect(terminal.buffer.cursorY, 0);
      expect(terminal.buffer.lines[0].getText(), wrapped);
      expect(terminal.buffer.lines[1].getText(), '续行');
      expect(terminal.buffer.lines[1].isWrapped, isTrue);

      terminal.write('\x1b[?1049hfullscreen');
      await tester.pump();
      await _rightClick(tester, finder);
      final clear = find.widgetWithText(MenuItemButton, '清屏');
      expect(tester.widget<MenuItemButton>(clear).onPressed, isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 320));
      expect(terminal.buffer.getText(), contains('fullscreen'));
      expect(fixture.sessionInputs, isEmpty);

      await _tap(tester, find.byTooltip('关闭 Shell'));
      await _until(tester, () => fixture.closedSessions == 1);
    });
  });

  testWidgets('workbench uses a separate window with SFTP and live metrics', (
    tester,
  ) async {
    tester.binding.platformDispatcher.platformBrightnessTestValue =
        Brightness.dark;
    addTearDown(
      tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
    );
    await _withApp(tester, const Size(1360, 900), (fixture) async {
      fixture.seedHosts();
      fixture.extraHosts.clear();
      fixture.terminalEnabled = true;
      fixture.trusted = _Fixture.firstFingerprint;
      fixture.failNextMonitor = true;
      final messenger = tester.binding.defaultBinaryMessenger;
      final launches = <Object?>[];
      final titles = <Object?>[];
      messenger.setMockMethodCallHandler(ackwrapWindowChannel, (call) async {
        switch (call.method) {
          case 'openSshWorkbench':
            launches.add(call.arguments);
            return true;
          case 'takeSshWorkbenchLaunch':
            return launches.first;
          case 'enableCustomCaption':
            return true;
          case 'setSshWorkbenchTitle':
            titles.add(call.arguments);
            return null;
          default:
            throw MissingPluginException();
        }
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(ackwrapWindowChannel, null),
      );
      addTearDown(() => initializeDesktopLanguage(const [Locale('zh')]));
      Future<ByteData?> native(MethodCall call) =>
          messenger.handlePlatformMessage(
            ackwrapWindowChannel.name,
            ackwrapWindowChannel.codec.encodeMethodCall(call),
            null,
          );
      await _tap(tester, _key('desktop-nav-advanced'));
      await _tap(tester, _key('desktop-nav-sshHosts'));
      await _action(tester, '工作台');
      expect(launches, hasLength(1));
      expect((launches.single as Map)['hostId'], 4);
      expect((launches.single as Map)['locale'], 'zh');
      expect(find.byType(TerminalView), findsNothing);
      expect(fixture.openedSessions, 0);
      await _tap(tester, _key('ssh-tab-credentials'));
      await _tap(tester, _key('ssh-tab-hosts'));
      await _action(tester, '工作台');
      expect(
        launches,
        hasLength(2),
      ); // Opening twice requests two native windows.

      await tester.pumpWidget(const SshWorkbenchWindow());
      final path = _key('ssh-sftp-path');
      final terminal = find.byType(TerminalView);
      await _wait(tester, find.text('fixture.txt'));
      expect(find.byType(Dialog), findsNothing);
      expect(
        tester.getTopLeft(path).dx,
        lessThan(tester.getTopLeft(terminal).dx),
      );
      expect(tester.getTopRight(terminal), const Offset(1360, 34));
      expect(tester.getBottomRight(terminal), const Offset(1360, 864));
      final view = tester.widget<TerminalView>(terminal);
      expect(view.theme.background.computeLuminance(), lessThan(.05));
      expect(view.theme.foreground.computeLuminance(), greaterThan(.7));
      view.terminal.write('\x1b[?1000h');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await _rightClick(tester, terminal);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(find.widgetWithText(MenuItemButton, '复制'), findsOneWidget);
      await _tap(tester, find.widgetWithText(MenuItemButton, '清屏'));
      view.terminal.write('\x1b[?1000l');
      await _rightClick(tester, terminal);
      final copy = find.widgetWithText(MenuItemButton, '复制');
      expect(copy, findsOneWidget);
      final fileReads = fixture.fileReads;
      await tester.tap(find.byTooltip('刷新目录'), kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(copy, findsNothing);
      expect(fixture.fileReads, fileReads);
      expect(tester.widget<TextField>(path).controller!.text, '/home/fixture');
      await _wait(tester, find.text('监控不可用'));
      await tester.pump(const Duration(seconds: 5));
      await _wait(tester, find.text('fixture-linux'));
      await tester.pump(const Duration(seconds: 3));
      await _wait(tester, find.text('CPU 25.0%'));
      expect(find.text('1.0 KiB/s'), findsOneWidget);
      expect(find.text('2.0 KiB/s'), findsOneWidget);
      await _tap(tester, _key('ssh-sftp-entry-fixture.txt'));
      await _tap(tester, find.byTooltip('编辑文本'));
      await _wait(tester, _key('ssh-sftp-text'));
      await tester.enterText(_key('ssh-sftp-text'), 'edited fixture content');
      await native(const MethodCall('setSshWorkbenchLocale', 'en'));
      await tester.pump();
      expect(titles.last, startsWith('SSH Workbench · '));
      expect(find.text('Edit fixture.txt'), findsOneWidget);
      expect(
        tester.widget<TextField>(_key('ssh-sftp-text')).controller!.text,
        'edited fixture content',
      );
      expect(fixture.openedSessions, 1);
      expect(fixture.closedSessions, 0);
      expect(
        tester.widget<TerminalView>(terminal).terminal,
        same(view.terminal),
      );
      await _action(tester, 'Save');
      await _wait(tester, find.text('Remote text saved.'));
      expect(find.text('Terminal connected'), findsOneWidget);
      await native(const MethodCall('setSshWorkbenchLocale', 'zh'));
      await tester.pump();
      await _wait(tester, find.text('远端文本已保存。'));
      expect(fixture.textSaved, 'edited fixture content');
      await _until(tester, () => fixture.fileReads >= 2);

      tester.view.physicalSize = const Size(420, 780);
      await tester.pump(const Duration(milliseconds: 350));
      final segments = find.byType(SegmentedButton<bool>);
      await _tap(
        tester,
        find.descendant(of: segments, matching: find.text('SFTP 文件')),
      );
      expect(path.hitTestable(), findsOneWidget);
      expect(fixture.openedSessions, 1);
      await _tap(
        tester,
        find.descendant(of: segments, matching: find.text('终端')),
      );
      expect(terminal.hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyG, character: 'g');
      await _until(tester, () => fixture.sessionInputs.contains('g'));
      await native(const MethodCall('setSshWorkbenchVisible', false));
      final beforeMinimize = fixture.monitorReads;
      await tester.pump(const Duration(seconds: 6));
      expect(fixture.monitorReads, beforeMinimize);
      await native(const MethodCall('setSshWorkbenchVisible', true));
      await _until(tester, () => fixture.monitorReads > beforeMinimize);
      await _waitForWorkbenchClose(
        tester,
        fixture,
        native(const MethodCall('prepareSshWorkbenchClose')),
      );
      expect(find.byType(TerminalView), findsNothing);
      final monitorReads = fixture.monitorReads;
      await tester.pump(const Duration(seconds: 6));
      expect(fixture.monitorReads, monitorReads);
    });
  });

  testWidgets(
    'managed Windows workbench reconnects through a newly published port',
    (tester) async {
      await _withApp(tester, const Size(1360, 900), (first) async {
        final second = (await tester.runAsync(_Fixture.start))!;
        for (final fixture in [first, second]) {
          fixture.terminalEnabled = true;
          fixture.trusted = _Fixture.firstFingerprint;
        }
        var published = first;
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(ackwrapWindowChannel, (call) async {
          return switch (call.method) {
            'takeSshWorkbenchLaunch' => {
              'endpoint': null,
              'token': null,
              'hostId': 4,
              'hostName': 'Fixture',
              'dark': false,
            },
            'managedServiceConnection' => {
              'pid': 42,
              'record': jsonEncode({
                'pid': 42,
                'port': published.server.port,
                'token': _Fixture.token,
              }),
            },
            'enableCustomCaption' => false,
            'setSshWorkbenchTitle' => null,
            _ => throw MissingPluginException(),
          };
        });
        try {
          await tester.pumpWidget(const SshWorkbenchWindow());
          await _wait(tester, find.text('fixture.txt'));
          expect(first.openedSessions, 1);
          published = second;
          await _tap(tester, find.byTooltip('重连'));
          await _until(tester, () => second.openedSessions == 1);
          await _wait(tester, find.text('fixture.txt'));
          expect(first.openedSessions, 1);
          expect(second.unauthorized, 0);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.runAsync(second.close);
          messenger.setMockMethodCallHandler(ackwrapWindowChannel, null);
        }
      });
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'Windows IME registers the workbench view and sends only committed text',
    (tester) async {
      await _withApp(tester, const Size(1360, 900), (fixture) async {
        fixture.terminalEnabled = true;
        fixture.trusted = _Fixture.firstFingerprint;
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(ackwrapWindowChannel, (call) async {
          switch (call.method) {
            case 'takeSshWorkbenchLaunch':
              return {
                'endpoint': 'http://127.0.0.1:${fixture.server.port}',
                'token': _Fixture.token,
                'hostId': 4,
                'hostName': 'Fixture',
                'dark': false,
              };
            case 'enableCustomCaption':
              return true;
            default:
              throw MissingPluginException();
          }
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(ackwrapWindowChannel, null),
        );
        await tester.pumpWidget(const SshWorkbenchWindow());
        final terminal = find.byType(TerminalView);
        final path = _key('ssh-sftp-path');
        await _wait(tester, find.text('fixture.txt'));
        final view = tester.state<TerminalViewState>(terminal);
        expect(_imeRect(tester), view.globalCursorRect);
        expect(
          view.globalCursorRect.left,
          greaterThan(tester.getTopRight(path).dx),
        );
        final registration =
            tester.testTextInput.log
                    .lastWhere((call) => call.method == 'TextInput.setClient')
                    .arguments
                as List;
        expect((registration[1] as Map)['viewId'], tester.view.viewId);
        Future<void> ime(TextEditingValue value) async {
          await messenger.handlePlatformMessage(
            SystemChannels.textInput.name,
            SystemChannels.textInput.codec.encodeMethodCall(
              MethodCall('TextInputClient.updateEditingState', [
                registration[0],
                value.toJSON(),
              ]),
            ),
            null,
          );
          await tester.pump();
        }

        // The first phonetic key can reach Flutter before the composing update.
        await tester.sendKeyEvent(LogicalKeyboardKey.keyN, character: 'n');
        await ime(
          const TextEditingValue(
            text: 'nihao',
            selection: TextSelection.collapsed(offset: 5),
            composing: TextRange(start: 0, end: 5),
          ),
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.digit1, character: '1');
        await tester.sendKeyEvent(LogicalKeyboardKey.space, character: ' ');
        expect(fixture.sessionInputs, isEmpty);
        await ime(
          const TextEditingValue(
            text: '你好',
            selection: TextSelection.collapsed(offset: 2),
          ),
        );
        await _until(tester, () => fixture.sessionInputs.isNotEmpty);
        expect(fixture.sessionInputs, ['你好']);
        await ime(
          const TextEditingValue(
            text: 'shijie',
            selection: TextSelection.collapsed(offset: 6),
            composing: TextRange(start: 0, end: 6),
          ),
        );
        await ime(TextEditingValue.empty);
        await ime(
          const TextEditingValue(
            text: '世界',
            selection: TextSelection.collapsed(offset: 2),
          ),
        );
        await _until(tester, () => fixture.sessionInputs.length >= 2);
        expect(fixture.sessionInputs, ['你好', '世界']);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyQ, character: 'q');
        await ime(
          const TextEditingValue(
            text: 'q',
            selection: TextSelection.collapsed(offset: 1),
          ),
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await _until(tester, () => fixture.sessionInputs.length >= 4);
        expect(fixture.sessionInputs, ['你好', '世界', 'q', '\r']);

        final initial = view.globalCursorRect;
        view.widget.terminal.write('\r\nfixture> ');
        await tester.pump();
        expect(_imeRect(tester), view.globalCursorRect);
        expect(view.globalCursorRect.top, greaterThan(initial.top));

        final wide = view.globalCursorRect;
        tester.view.physicalSize = const Size(1150, 830);
        await tester.pump();
        expect(_imeRect(tester), view.globalCursorRect);
        expect(view.globalCursorRect.left, lessThan(wide.left));

        await _tap(tester, path);
        final editor = tester.widget<EditableText>(
          find.descendant(of: path, matching: find.byType(EditableText)),
        );
        expect(editor.focusNode.hasPrimaryFocus, isTrue);
        tester.testTextInput.log.clear();
        view.widget.terminal.write('background output');
        await tester.pump();
        expect(_imeRect(tester), isNull);

        await _tap(tester, terminal);
        expect(_imeRect(tester), view.globalCursorRect);
        final closing = messenger.handlePlatformMessage(
          ackwrapWindowChannel.name,
          ackwrapWindowChannel.codec.encodeMethodCall(
            const MethodCall('prepareSshWorkbenchClose'),
          ),
          null,
        );
        await _waitForWorkbenchClose(tester, fixture, closing);
      });
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
}

Rect? _imeRect(WidgetTester tester) {
  final calls = tester.testTextInput.log.where(
    (call) => call.method == 'TextInput.setMarkedTextRect',
  );
  if (calls.isEmpty) return null;
  final fields = calls.last.arguments as Map;
  return Rect.fromLTWH(
    (fields['x'] as num).toDouble(),
    (fields['y'] as num).toDouble(),
    (fields['width'] as num).toDouble(),
    (fields['height'] as num).toDouble(),
  );
}

Finder _key(String value) => find.byKey(ValueKey(value));
Finder _field(String label) => _key('advanced-field-$label');

Future<void> _withApp(
  WidgetTester tester,
  Size size,
  Future<void> Function(_Fixture) run,
) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final fixture = (await tester.runAsync(_Fixture.start))!;
  try {
    await tester.pumpWidget(
      AckwrapDesktopApp(
        initialEndpoint: 'http://127.0.0.1:${fixture.server.port}',
        initialToken: _Fixture.token,
        probe: (_) async => (address: null, milliseconds: null, details: null),
      ),
    );
    await _wait(tester, find.text('已停止'));
    await run(fixture);
    expect(fixture.unauthorized, 0);
    expect(fixture.unexpected, isEmpty);
    expect(tester.takeException(), isNull);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(fixture.close);
    if (fixture.terminalEnabled) {
      // A widget test runs dart:io's WebSocket close handshake on a fake clock.
      await tester.pump(const Duration(seconds: 6));
    }
  }
}

Future<void> _action(WidgetTester tester, String label) =>
    _tap(tester, find.widgetWithText(AckwrapActionButton, label));

Future<void> _rightClick(WidgetTester tester, Finder terminal) async {
  await tester.tapAt(
    tester.getTopLeft(terminal) + const Offset(60, 60),
    buttons: kSecondaryMouseButton,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _enter(WidgetTester tester, String label, String value) async {
  final field = _field(label);
  await tester.ensureVisible(field);
  await tester.pump(const Duration(milliseconds: 250));
  await tester.enterText(field, value);
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await _wait(tester, target);
  await Scrollable.ensureVisible(tester.element(target), alignment: .5);
  await tester.pump(const Duration(milliseconds: 250));
  await tester.tap(target);
  await tester.pump(const Duration(milliseconds: 320));
}

Future<void> _wait(WidgetTester tester, Finder finder) =>
    _until(tester, () => finder.evaluate().isNotEmpty, 'Missing $finder');

Future<void> _waitForWorkbenchClose(
  WidgetTester tester,
  _Fixture fixture,
  Future<ByteData?> closing,
) async {
  var replied = false;
  final response = closing.then((result) {
    replied = true;
    return result;
  });
  // The server observes the DELETE before its reply reaches Dart. Keep
  // pumping both clocks until the close channel acknowledges shutdown.
  await _until(tester, () => fixture.closedSessions == 1 && replied);
  ackwrapWindowChannel.codec.decodeEnvelope((await response)!);
}

Future<void> _until(
  WidgetTester tester,
  bool Function() condition, [
  String failure = 'Loopback result did not arrive.',
]) async {
  for (var i = 0; i < 160; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (condition()) {
      await tester.pump(const Duration(milliseconds: 280));
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
  }
  fail(failure);
}

class _Fixture {
  _Fixture(this.server);

  static const token = 'synthetic-advanced-token';
  static const nodeUid = '0000000000000009';
  static const share = 'socks5://fixture:dummy@127.0.0.1:18081#fixture';
  static const firstFingerprint =
      'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
  static const secondFingerprint =
      'SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB';
  static const privateError = 'synthetic ignored raw error';
  static const savedPassword = '  synthetic <密码>& \t ';
  static const entryPath = '/api/v1/advanced/node-exposures';
  static const sshPath = '/api/v1/advanced/ssh';
  static const sshShare = 'ackwrap-ssh-v1.Zml4dHVyZQ';
  static const sharePassword = 'synthetic-share-password';
  static const mcpToken = 'synthetic-ssh-mcp-token-for-test-only';
  final HttpServer server;
  final mutations =
      <({String method, String path, Map<String, Object?> body})>[];
  final unexpected = <String>[];
  final trustRequests = <String>[];
  Map<String, Object?>? entry, credential, host;
  final extraCredentials = <Map<String, Object?>>[];
  final extraHosts = <Map<String, Object?>>[];
  Map<String, Object?> mcp = {
    'enabled': false,
    'token_configured': false,
    'local_enabled': false,
    'local_name': '本机',
    'endpoint_path': '/mcp/ssh',
  };
  int unauthorized = 0, listReads = 0;
  int mcpReads = 0;
  bool hide = false, enabledNodesOnly = false;
  bool failPasswordReveal = false;
  bool loseImportResponse = false;
  String? trusted;
  String observed = firstFingerprint;
  String status = 'unknown';
  int latency = 19;
  String? challengeId;
  int _challengeCount = 0;
  bool terminalEnabled = false;
  bool failNextMonitor = false;
  int monitorReads = 0;
  int openedSessions = 0, closedSessions = 0, fileReads = 0;
  String? sessionId, textSaved;
  final sessionInputs = <String>[];
  final terminalSizes = <(int, int)>[];
  final _sockets = <WebSocket>{};
  static final _attach = ''.padLeft(64, 'a');
  static final _sftp = ''.padLeft(64, 'b');
  static final _textHash = ''.padLeft(64, 'c');

  static Future<_Fixture> start() async {
    final fixture = _Fixture(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    fixture.server.listen(fixture._handle);
    return fixture;
  }

  Future<void> close() async {
    for (final socket in _sockets.toList()) {
      await socket.close();
    }
    await server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    final method = request.method;
    if (request.headers.value(HttpHeaders.authorizationHeader) !=
        'Bearer $token') {
      unauthorized++;
      await _reply(request, null, 401);
      return;
    }
    if (path == '/api/v1/realtime/ws') {
      if (terminalEnabled) {
        await _terminal(request);
      } else {
        await _reply(request, null, 503);
      }
      return;
    }
    final raw = await utf8.decoder.bind(request).join();
    final body = raw.isEmpty
        ? <String, Object?>{}
        : (jsonDecode(raw) as Map<String, dynamic>);
    if (method != 'GET') {
      mutations.add((method: method, path: path, body: body));
    }
    if (terminalEnabled && path == '$sshPath/hosts/4/sessions') {
      if (trusted == null) {
        await _testHost(request);
      } else {
        sessionId = (++openedSessions).toRadixString(16).padLeft(48, '0');
        await _reply(request, {
          'session_id': sessionId,
          'attach_token': _attach,
          'sftp_token': _sftp,
          'expires_at': DateTime.now()
              .add(const Duration(minutes: 1))
              .millisecondsSinceEpoch,
        });
      }
      return;
    }
    if (terminalEnabled && path.startsWith('$sshPath/sessions/')) {
      await _sessionRequest(request, body);
      return;
    }
    final result = switch ((method, path)) {
      ('GET', '/api/v1/runtime') => {
        'core_mode': 'embedded',
        'platform': 'windows',
        'status': 'stopped',
      },
      ('GET', '/api/v1/config/reconcile') => {'status': 'idle'},
      ('GET', '/api/v1/config/status') => {'has_config': true},
      ('GET', '/api/v1/settings/inbound-mode') => {'mode': 'mixed'},
      ('GET', '/api/v1/settings/proxy-mode') => {'mode': 'rule'},
      ('GET', '/api/v1/runtime/summary') => {
        'monthly_traffic': {'upload_bytes': 0, 'download_bytes': 0},
      },
      ('GET', '/api/v1/nodes') => _nodes(request),
      ('GET', entryPath) => _listEntries(),
      ('POST', entryPath) => _saveEntry(body),
      ('PUT', '$entryPath/1') => _saveEntry(body),
      ('DELETE', '$entryPath/1') => _removeEntry(),
      ('GET', '$entryPath/1/share') => {'uri': share},
      ('GET', '$sshPath/settings') => {'hide_host_address': hide},
      ('PUT', '$sshPath/settings') => {
        'hide_host_address': hide = body['hide_host_address'] as bool,
      },
      ('GET', '$sshPath/credentials') => [?(credential), ...extraCredentials],
      ('POST', '$sshPath/credentials/3/reveal-password')
          when !failPasswordReveal =>
        {'password': savedPassword},
      ('POST', '$sshPath/credentials') => _saveCredential(body),
      ('GET', '$sshPath/hosts') => [
        for (final other in extraHosts) _viewHost(other),
        if (host != null) _viewHost(),
      ],
      ('GET', '$sshPath/hosts/4') => _viewHost(),
      ('POST', '$sshPath/hosts') ||
      ('PUT', '$sshPath/hosts/4') => _saveHost(body),
      ('POST', '$sshPath/hosts/share') => _shareHosts(body),
      ('GET', '$sshPath/mcp/settings') => _readMcp(),
      ('PUT', '$sshPath/mcp/settings') => _saveMcp(body),
      ('GET', '$sshPath/hosts/4/host-key') => _keyPayload(trusted!),
      ('POST', '$sshPath/hosts/4/host-key/trust') => _trust('trust', body),
      ('POST', '$sshPath/hosts/4/host-key/rotate') => _trust('rotate', body),
      ('DELETE', '$sshPath/hosts/4/host-key') => _clearKey(),
      _ => null,
    };
    if (result != null) {
      await _reply(request, result);
    } else if (method == 'POST' && path == '$sshPath/hosts/4/test') {
      await _testHost(request);
    } else if (method == 'POST' && path == '$sshPath/hosts/import') {
      await _importHosts(request, body);
    } else if (method == 'POST' &&
        path == '$sshPath/credentials/3/reveal-password') {
      await _reply(request, {
        'error': {'code': 'SSH_SECRET_DECRYPT_FAILED', 'message': privateError},
      }, 500);
    } else if (method == 'DELETE' && path == '$sshPath/credentials/3') {
      await _reply(request, {
        'error': {'code': 'SSH_RESOURCE_IN_USE', 'message': privateError},
      }, 409);
    } else {
      unexpected.add('$method $path');
      await _reply(request, null, 404);
    }
  }

  Object _nodes(HttpRequest request) {
    enabledNodesOnly = request.uri.queryParameters['enabled'] == 'true';
    return {
      'items': [
        {
          'uid': nodeUid,
          'subscription_id': 9,
          'name': '示例节点',
          'type': 'ss',
          'subscription_name': '样例来源',
          'enabled': true,
          'preferred': false,
          'latency_ms': 0,
          'status': 'unknown',
        },
      ],
      'total': 1,
    };
  }

  Object _listEntries() {
    listReads++;
    return [?(entry)];
  }

  Object _saveEntry(Map<String, Object?> body) => entry = {
    ...?entry,
    ...body,
    'id': 1,
    'has_password':
        body.containsKey('password') || entry?['has_password'] == true,
    'node_name': '示例节点',
    'node_type': 'ss',
    'subscription_name': '样例来源',
    'node_exists': true,
    'node_enabled': true,
  }..remove('password');

  Object _removeEntry() {
    entry = null;
    return {'success': true};
  }

  Object _saveCredential(Map<String, Object?> body) => credential = {
    'id': 3,
    'name': body['name'],
    'auth_type': body['auth_type'],
    'has_secret': true,
    'updated_at': 1760000000000,
  };

  Object _saveHost(Map<String, Object?> body) {
    final address = body['keep_host_address'] == true
        ? host!['host']
        : body['host'];
    host = {
      ...body,
      'id': 4,
      'host': address,
      'credential_name': '测试凭据',
      if (body['node_exposure_id'] == 1) 'node_exposure_name': entry?['name'],
    };
    return _viewHost();
  }

  Map<String, Object?> _viewHost([Map<String, Object?>? item]) => {
    ...(item ?? host!),
    if (hide) ...{'host': '***', 'host_hidden': true},
    'host_key_status': trusted == null ? 'unknown' : 'trusted',
    'last_status': status,
    'last_latency_ms': status == 'available' ? latency : 0,
    'last_checked_at': status == 'unknown' ? 0 : 1760000000000,
  };

  void seedHosts() {
    _saveCredential({'name': '测试凭据', 'auth_type': 'password'});
    _saveHost({
      'name': '第一台测试主机',
      'group_name': '',
      'host': 'fixture.invalid',
      'port': 22,
      'username': 'fixture-user',
      'credential_id': 3,
      'terminal_type': 'xterm-256color',
      'connection_mode': 'direct',
      'enabled': true,
      'notes': '',
    });
    extraHosts.add({...host!, 'id': 5, 'name': '第二台测试主机'});
  }

  Object _shareHosts(Map<String, Object?> body) {
    if (body['password'] != sharePassword) {
      unexpected.add('Incorrect share input');
    }
    return {'code': sshShare, 'host_count': (body['host_ids'] as List).length};
  }

  Future<void> _importHosts(
    HttpRequest request,
    Map<String, Object?> body,
  ) async {
    if (body['code'] != sshShare) unexpected.add('Incorrect import input');
    if (body['password'] != sharePassword) {
      await _reply(request, {
        'error': {'code': 'SSH_SHARE_DECRYPT_FAILED', 'message': privateError},
      }, 400);
      return;
    }
    if (loseImportResponse) {
      extraHosts.insert(0, {...host!, 'id': 7, 'name': '回执丢失的测试主机'});
      await _reply(request, null, 502);
      return;
    }
    extraHosts.insert(0, {...host!, 'id': 6, 'name': '导入的测试主机'});
    await _reply(request, {
      'success': true,
      'host_count': 1,
      'converted_to_direct_count': 1,
    });
  }

  Object _readMcp() {
    mcpReads++;
    return mcp;
  }

  Future<void> _terminal(HttpRequest request) async {
    final socket = await WebSocketTransformer.upgrade(request);
    _sockets.add(socket);
    void send(String type, Map<String, Object?> data) {
      socket.add(jsonEncode({'type': type, 'data': data}));
    }

    socket.listen((message) {
      final command = jsonDecode(message as String) as Map<String, dynamic>;
      final data = command['data'] as Map<String, dynamic>;
      final id = data['session_id'];
      if (id != sessionId || id == null) {
        unexpected.add('commands to a stale terminal session');
        return;
      }
      switch (command['type']) {
        case 'ssh.session.attach':
          if (data['attach_token'] != _attach) {
            unexpected.add('missing attach authorization');
          }
          send('ssh.session.status', {'session_id': id, 'status': 'attached'});
          send('ssh.session.output', {
            'session_id': 'other',
            'content': base64Encode(utf8.encode('other-session-output')),
          });
          final output = utf8.encode('示例终端\x1b[32m!\x1b[0m');
          for (final chunk in [
            output.take(2).toList(),
            output.skip(2).toList(),
          ]) {
            send('ssh.session.output', {
              'session_id': id,
              'content': base64Encode(chunk),
            });
          }
        case 'ssh.session.input':
          sessionInputs.add(
            utf8.decode(base64Decode(data['content'] as String)),
          );
        case 'ssh.session.resize':
          terminalSizes.add((data['columns'] as int, data['rows'] as int));
        default:
          unexpected.add('unsupported terminal command');
      }
    }, onDone: () => _sockets.remove(socket));
  }

  Future<void> _sessionRequest(
    HttpRequest request,
    Map<String, Object?> body,
  ) async {
    final path = request.uri.path;
    final session = '$sshPath/sessions/$sessionId';
    if (request.method == 'DELETE' && request.uri.pathSegments.length == 6) {
      if (path != session) {
        await _reply(request, null, 404);
        return;
      }
      closedSessions++;
      await _reply(request, {'success': true});
      return;
    }
    if (request.headers.value('X-SSH-Session-Token') != _sftp ||
        request.uri.queryParameters.keys.any((key) => key.contains('token'))) {
      unauthorized++;
      await _reply(request, null, 401);
      return;
    }
    if (path == '$session/monitor' && request.method == 'GET') {
      final sample = ++monitorReads;
      if (failNextMonitor) {
        failNextMonitor = false;
        await _reply(request, {
          'error': {'code': 'SSH_MONITOR_UNAVAILABLE', 'message': privateError},
        }, 503);
        return;
      }
      await _reply(request, {
        'hostname': 'fixture-linux',
        'username': 'fixture',
        'cpu_total': 1000 + sample * 100,
        'cpu_idle': 800 + sample * 75,
        'memory_total_bytes': 8 << 30,
        'memory_available_bytes': 5 << 30,
        'network_received_bytes': sample * 3 * 1024,
        'network_transmitted_bytes': sample * 6 * 1024,
        'uptime_seconds': 3600,
        'login_sessions': 2,
        'collected_at': 1760000000000 + sample * 3000,
        'disks': [
          {
            'mount_point': '/',
            'total_bytes': 10 << 30,
            'used_bytes': 4 << 30,
            'usage_percent': 40,
          },
        ],
      });
      return;
    }
    if (path == '$session/sftp') {
      fileReads++;
      await _reply(request, {
        'path': '/home/fixture',
        'parent': '/home',
        'home': '/home/fixture',
        'entries': [
          {
            'name': 'fixture.txt',
            'path': '/home/fixture/fixture.txt',
            'is_dir': false,
            'is_symlink': false,
            'size': 17,
            'modified_at': 1760000000000,
          },
        ],
      });
      return;
    }
    if (path == '$session/sftp/text') {
      if (request.method == 'PUT') {
        if (body['expected_sha256'] != _textHash ||
            body['path'] != '/home/fixture/fixture.txt') {
          unexpected.add('invalid SFTP version or path');
        }
        textSaved = body['content'] as String?;
      }
      await _reply(request, {
        'content': textSaved ?? 'synthetic content',
        'sha256': _textHash,
      });
      return;
    }
    unexpected.add('${request.method} $path');
    await _reply(request, null, 404);
  }

  Object _saveMcp(Map<String, Object?> body) {
    final generate = body['generate_token'] == true;
    mcp = {
      ...mcp,
      'enabled': body['enabled'],
      'local_enabled': body['local_enabled'],
      'local_name': body['local_name'],
      if (generate) 'token_configured': true,
    };
    return {...mcp, if (generate) 'token': mcpToken};
  }

  Future<void> _testHost(HttpRequest request) async {
    if (observed == trusted) {
      status = 'available';
      await _reply(request, {'success': true, 'latency_ms': latency});
      return;
    }
    status = 'host_key_pending';
    challengeId = (++_challengeCount).toRadixString(16).padLeft(48, '0');
    await _reply(request, {
      'error': {
        'code': trusted == null
            ? 'SSH_HOST_KEY_UNKNOWN'
            : 'SSH_HOST_KEY_CHANGED',
        'message': privateError,
        'details': {
          'challenge_id': challengeId,
          'fingerprint_sha256': observed,
          'key_type': 'ssh-ed25519',
          'expires_at': DateTime.now()
              .add(const Duration(minutes: 2))
              .millisecondsSinceEpoch,
          if (trusted != null) 'trusted_fingerprint': trusted,
        },
      },
    }, 409);
  }

  Object _trust(String kind, Map<String, Object?> body) {
    if (body['challenge_id'] != challengeId ||
        body['fingerprint_sha256'] != observed ||
        (kind == 'rotate') != (trusted != null)) {
      unexpected.add('Invalid key confirmation');
      return {};
    }
    trustRequests.add(kind);
    trusted = observed;
    status = 'unknown';
    return _keyPayload(observed);
  }

  Object _clearKey() {
    trusted = null;
    status = 'unknown';
    return {'success': true};
  }

  static Object _keyPayload(String fingerprint) => {
    'host_id': 4,
    'key_type': 'ssh-ed25519',
    'fingerprint_sha256': fingerprint,
  };

  static Future<void> _reply(
    HttpRequest request,
    Object? data, [
    int code = 200,
  ]) async {
    request.response
      ..statusCode = code
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(data));
    await request.response.close();
  }
}
