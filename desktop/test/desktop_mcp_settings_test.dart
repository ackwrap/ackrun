import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/desktop_settings_api.dart';
import 'package:ackwrap_desktop/mcp_client_installer.dart';
import 'package:ackwrap_desktop/ui/settings_page.dart';
import 'package:ackwrap_desktop/ui/workspace_page_insets.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('MCP preview shares formats but local actions stay on desktop', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    for (final mobile in [false, true]) {
      final fixture = _Fixture()..settings = _on;
      final installer = _PreviewInstaller();
      tester.view.physicalSize = Size(mobile ? 375 : 1280, 900);
      final pane = McpSettingsPane(
        api: fixture.api,
        endpoint: Uri.parse(_origin),
        installer: installer,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(
            Brightness.dark,
            density: mobile ? AckwrapDensity.mobile : AckwrapDensity.compact,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: mobile
                  ? SystemVpnScope(
                      connected: false,
                      pending: false,
                      label: 'VPN',
                      toggle: null,
                      child: pane,
                    )
                  : pane,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tap(tester, 'mcp-details');
      expect(_preview(tester), contains('<MCP_TOKEN>'));
      expect(_key('mcp-install-local'), findsNothing);
      await _tap(tester, 'mcp-format-codex');
      expect(_preview(tester), contains('<MCP_TOKEN>'));
      expect(_key('mcp-install-local'), mobile ? findsNothing : findsOneWidget);
      expect(installer.inspections, mobile ? 0 : 1);
      expect(fixture.calls, ['GET']);
      expect(tester.takeException(), isNull);
    }
  });

  test('export accepts only direct loopback or LAN HTTP(S) MCP addresses', () {
    for (final address in [
      'http://127.0.0.1:18080/mcp',
      'http://127.0.0.2/mcp',
      'http://localhost/mcp/',
      'https://192.168.1.10:8443/mcp',
      'http://172.31.5.6/mcp',
      'http://[::1]/mcp',
      'http://[fd00::1]/mcp',
      'https://[fe80::1]/mcp',
      'http://[::ffff:192.168.1.1]/mcp',
    ]) {
      expect(parseMcpExportAddress(address), Uri.parse(address));
    }
    for (final address in [
      'https://fixture.invalid/mcp',
      'http://192.0.2.1/mcp',
      'http://[2001:db8::1]/mcp',
      'http://0.0.0.0/mcp',
      'http://127.0.0.1:0/mcp',
      'http://127.0.0.1:65536/mcp',
      'http://127.0.0.1@fixture.invalid/mcp',
      'http://fixture-only@127.0.0.1/mcp',
      'http://@127.0.0.1/mcp',
      'http://127.0.0.1/mcp?fixture=1',
      'http://127.0.0.1/mcp#fragment',
      'http://127.0.0.1/api/v1/mcp/settings',
      'http://127.0.0.1/mcp/other',
      'ftp://127.0.0.1/mcp',
    ]) {
      expect(parseMcpExportAddress(address), isNull, reason: address);
    }
  });

  test(
    'settings GET does not accept a credential or a different route',
    () async {
      final fixture = _Fixture();
      for (final data in [
        {..._off, 'token': _sampleToken(1), 'token_configured': true},
        {..._off, 'endpoint_path': '//fixture.invalid/mcp'},
        {..._off, 'endpoint_path': '/advanced/ssh/mcp'},
        {..._off, 'enabled': true},
      ]) {
        fixture.settings = data;
        await expectLater(
          fixture.api.getMcpSettings(),
          throwsA(isA<ApiException>()),
        );
      }
      expect(fixture.writes, isEmpty);
    },
  );

  testWidgets('MCP fields and actions stack below 640 px', (tester) async {
    final fixture = _Fixture()..settings = _on;
    await _open(tester, fixture, width: 640);
    final address = _key('mcp-address');
    final copy = _key('mcp-copy-address');
    expect(tester.getSize(address).height, 34);
    expect(tester.getSize(copy).height, 28);
    expect(tester.getTopLeft(copy).dy, tester.getTopLeft(address).dy);
    expect(tester.getTopLeft(copy).dx - tester.getTopRight(address).dx, 8);
    await tester.tap(address);
    await tester.pump();
    final focus = tester
        .widget<EditableText>(find.byType(EditableText))
        .focusNode;
    expect(focus.hasFocus, isTrue);

    for (final width in [639.0, 365.0]) {
      tester.view.physicalSize = Size(width, 1080);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(copy).dy - tester.getBottomLeft(address).dy, 8);
      expect(tester.getTopLeft(copy).dx, tester.getTopLeft(address).dx);
      expect(focus.hasFocus, isTrue);
    }
    await _tap(tester, 'mcp-details');
    final scroll = tester.widget<SingleChildScrollView>(
      find
          .descendant(
            of: _key('mcp-preview-box'),
            matching: find.byType(SingleChildScrollView),
          )
          .first,
    );
    expect(scroll.scrollDirection, Axis.horizontal);
    expect(scroll.controller!.position.maxScrollExtent, greaterThan(0));
    expect(fixture.calls, ['GET']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('touch density keeps 48 px targets with larger text', (
    tester,
  ) async {
    await _open(
      tester,
      _Fixture(),
      width: 365,
      density: AckwrapDensity.touch,
      scale: 1.5,
    );
    for (final name in [
      'mcp-address',
      'mcp-save',
      'mcp-copy-address',
      'mcp-details',
    ]) {
      expect(tester.getSize(_key(name)).height, greaterThanOrEqualTo(48));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('enable is a draft; Enter saves and receives one masked token', (
    tester,
  ) async {
    final pending = Completer<void>();
    final fixture = _Fixture()..beforeWrite = () => pending.future;
    await _open(tester, fixture);
    expect(_status(tester), '已关闭');
    expect(_button(tester, 'mcp-copy-config').onPressed, isNull);
    await _tap(tester, 'mcp-enabled');
    expect(_status(tester), '已关闭');
    expect(fixture.calls, ['GET']);

    _button(tester, 'mcp-save').focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(_button(tester, 'mcp-save').onPressed, isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(fixture.calls, ['GET', 'GET', 'PUT']);
    expect(fixture.writes, [
      {'enabled': true, 'generate_token': true},
    ]);
    pending.complete();
    await tester.pumpAndSettle();
    expect(_status(tester), '已启用');
    expect(_token(tester).obscureText, isTrue);
    expect(_token(tester).readOnly, isTrue);
    expect(_token(tester).controller!.text, _sampleToken(1));
    expect(find.text('复制完整配置'), findsOneWidget);
    expect(fixture.unexpected, isEmpty);
  });

  testWidgets(
    'preview is redacted and clipboard writes require explicit actions',
    (tester) async {
      final copied = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(call.arguments['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final fixture = _Fixture();
      await _open(tester, fixture);
      await _tap(tester, 'mcp-enabled');
      await _tap(tester, 'mcp-save');
      await _tap(tester, 'mcp-details');
      expect(_preview(tester), contains('Bearer <MCP_TOKEN>'));
      expect(_preview(tester), isNot(contains(_sampleToken(1))));
      expect(copied, isEmpty);

      await _tap(tester, 'mcp-reveal');
      expect(_token(tester).obscureText, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(_token(tester).obscureText, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(_token(tester).obscureText, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(_token(tester).obscureText, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      const invalid = 'https://fixture.invalid/mcp?secret=fixture-only';
      final address = _key('mcp-address');
      await tester.enterText(address, invalid);
      await tester.pump();
      expect(_preview(tester), isNot(contains('fixture-only')));
      await _tap(tester, 'mcp-copy-config');
      expect(find.textContaining('不含凭据'), findsOneWidget);
      expect(copied, isEmpty);

      const exported = 'http://192.168.1.10:8080/mcp';
      await tester.enterText(address, exported);
      await tester.pump();
      expect(_preview(tester), contains(exported));
      await _tap(tester, 'mcp-copy-address');
      await _tap(tester, 'mcp-copy-token');
      await _tap(tester, 'mcp-copy-config');
      expect(copied.take(2), [exported, _sampleToken(1)]);
      expect(copied, hasLength(3));
      expect(jsonDecode(copied.last)['mcpServers']['ackrun'], {
        'url': exported,
        'headers': {'Authorization': 'Bearer ${_sampleToken(1)}'},
      });
      expect(fixture.calls, ['GET', 'GET', 'PUT']);
      expect(fixture.unexpected, isEmpty);

      await _tap(tester, 'settings-general');
      await _tap(tester, 'settings-mcp');
      expect(_key('mcp-token'), findsNothing);
      expect(find.text('复制配置模板'), findsOneWidget);
      expect(
        tester.widget<TextField>(address).controller!.text,
        '$_origin/mcp',
      );
      await _tap(tester, 'mcp-copy-config');
      expect(copied.last, contains('Bearer <MCP_TOKEN>'));
      expect(copied.last, isNot(contains(_sampleToken(1))));
    },
  );

  testWidgets('replacing a token needs confirmation, including when disabled', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _open(tester, fixture);
    await _tap(tester, 'mcp-issue');
    expect(_status(tester), '已关闭');
    expect(_token(tester).controller!.text, _sampleToken(1));
    expect(fixture.writes, [
      {'enabled': false, 'generate_token': true},
    ]);
    await _tap(tester, 'mcp-issue');
    expect(find.text('更换 MCP Token？'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('更换 MCP Token？'), findsNothing);
    expect(fixture.writes, hasLength(1));

    await _tap(tester, 'mcp-issue');
    await _tap(tester, 'mcp-confirm-rotate');
    expect(_token(tester).controller!.text, _sampleToken(2));
    expect(_token(tester).obscureText, isTrue);
    await _tap(tester, 'mcp-enabled');
    await _tap(tester, 'mcp-save');
    await _tap(tester, 'mcp-enabled');
    await _tap(tester, 'mcp-save');
    expect(fixture.writes, [
      {'enabled': false, 'generate_token': true},
      {'enabled': false, 'generate_token': true},
      {'enabled': true, 'generate_token': false},
      {'enabled': false, 'generate_token': false},
    ]);
    expect(_status(tester), '已关闭');
    expect(fixture.settings['token_configured'], isTrue);
  });

  testWidgets(
    'read and uncertain write failures recover without echoing errors',
    (tester) async {
      final fixture = _Fixture()..readFails = true;
      await _open(tester, fixture);
      expect(find.text('无法读取 MCP 配置。'), findsOneWidget);
      expect(_key('mcp-save'), findsNothing);
      expect(find.textContaining('fixture-secret'), findsNothing);
      fixture.readFails = false;
      await _tapText(tester, '重新加载');

      await _tap(tester, 'mcp-enabled');
      fixture.writeFails = true;
      await _tap(tester, 'mcp-save');
      expect(find.textContaining('无法确认 MCP 配置是否已保存'), findsOneWidget);
      expect(find.textContaining('fixture-secret'), findsNothing);
      expect(_key('mcp-token'), findsNothing);
      expect(fixture.writes, hasLength(1));
      await _tapText(tester, '重新加载');
      expect(_status(tester), '已启用');
      expect(find.text('更换 Token'), findsOneWidget);
      expect(_key('mcp-token'), findsNothing);
      expect(fixture.writes, hasLength(1));
    },
  );

  testWidgets('a changed server snapshot blocks a stale draft before PUT', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _open(tester, fixture);
    await _tap(tester, 'mcp-enabled');
    fixture.settings = _on;
    await _tap(tester, 'mcp-save');
    expect(find.textContaining('后端 MCP 配置已变化'), findsOneWidget);
    expect(fixture.calls, ['GET', 'GET']);
    expect(fixture.writes, isEmpty);
  });

  testWidgets('replacing the connection drops a late issued token', (
    tester,
  ) async {
    final pending = Completer<void>();
    final fixture = _Fixture()..beforeWrite = () => pending.future;
    await _open(tester, fixture);
    await _tap(tester, 'mcp-issue');
    expect(fixture.writes, hasLength(1));

    final replacement = _Fixture();
    await tester.pumpWidget(_app(replacement));
    await tester.pumpAndSettle();
    expect(_status(tester), '已关闭');
    expect(replacement.calls, ['GET']);
    pending.complete();
    await tester.pumpAndSettle();
    expect(_key('mcp-token'), findsNothing);
    expect(find.text('MCP 配置已保存'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('local client installer merges, backs up, and removes entries safely', () async {
    final home = await Directory.systemTemp.createTemp('ackwrap_mcp_client_');
    addTearDown(() async {
      if (await home.exists()) await home.delete(recursive: true);
    });
    final installer = McpClientInstaller(homeDirectoryOverride: home);
    const endpoint = 'http://127.0.0.1:8080/mcp';
    final token = _sampleToken(9);

    // Seed existing Claude and Codex files with unrelated user entries.
    final claudeFile = installer.resolveConfigFile(McpClientFormat.claudeCode)!;
    await claudeFile.writeAsString(
      jsonEncode({
        'theme': 'dark',
        'mcpServers': {
          'other': {'url': 'http://127.0.0.1:9000/mcp'},
        },
      }),
    );
    final codexFile = installer.resolveConfigFile(McpClientFormat.codex)!;
    await codexFile.parent.create(recursive: true);
    await codexFile.writeAsString(
      'model = "gpt-5"\n\n[mcp_servers.other]\nurl = "http://127.0.0.1:9000/mcp"\n',
    );

    await expectLater(
      installer.install(
        format: McpClientFormat.claudeCode,
        clientName: 'ackrun',
        address: endpoint,
        token: '<MCP_TOKEN>',
      ),
      throwsFormatException,
    );

    for (final format in [
      McpClientFormat.antigravity,
      McpClientFormat.claudeCode,
      McpClientFormat.codex,
    ]) {
      await installer.install(
        format: format,
        clientName: 'ackrun',
        address: endpoint,
        token: token,
      );
      final status = await installer.inspect(format, 'ackrun');
      expect(status?.fileExists, isTrue);
      expect(status?.entryConfigured, isTrue);
    }

    final claudeDecoded =
        jsonDecode(await claudeFile.readAsString()) as Map<String, Object?>;
    expect(claudeDecoded['theme'], 'dark');
    final claudeServers = claudeDecoded['mcpServers'] as Map<String, Object?>;
    expect(claudeServers.containsKey('other'), isTrue);
    expect((claudeServers['ackrun'] as Map)['url'], endpoint);
    expect(await File('${claudeFile.path}.ackwrap.bak').exists(), isTrue);

    final codexContent = await codexFile.readAsString();
    expect(codexContent, contains('model = "gpt-5"'));
    expect(codexContent, contains('[mcp_servers.other]'));
    expect(codexContent, contains('[mcp_servers.ackrun]'));

    expect(
      await installer.uninstall(
        format: McpClientFormat.codex,
        clientName: 'ackrun',
      ),
      isTrue,
    );
    final afterCodex = await codexFile.readAsString();
    expect(afterCodex, contains('[mcp_servers.other]'));
    expect(afterCodex, isNot(contains('[mcp_servers.ackrun]')));
    final codexBackupAfterUninstall = await File(
      '${codexFile.path}.ackwrap.bak',
    ).readAsString();
    expect(codexBackupAfterUninstall, isNot(contains(token)));
  });

  test(
    'installer handles BOM, commented/quoted Codex headers, and redacts uninstall backups',
    () async {
      final home = await Directory.systemTemp.createTemp('ackwrap_mcp_bom_');
      addTearDown(() async {
        if (await home.exists()) await home.delete(recursive: true);
      });
      final installer = McpClientInstaller(homeDirectoryOverride: home);
      const endpoint = 'http://127.0.0.1:8080/mcp';
      final oldToken = _sampleToken(7);
      final newToken = _sampleToken(8);

      // Seed Codex TOML with UTF-8 BOM, spaced/quoted/commented ackrun headers,
      // and inline-commented unrelated sections immediately afterwards.
      final codexFile = installer.resolveConfigFile(McpClientFormat.codex)!;
      await codexFile.parent.create(recursive: true);
      await codexFile.writeAsString(
        '\uFEFFmodel = "gpt-5"\n\n'
        '[ mcp_servers . "ackrun" ] # managed\n'
        'url = "http://127.0.0.1:8080/mcp"\n'
        '[mcp_servers.ackrun.http_headers] # auth\n'
        'Authorization = "Bearer $oldToken"\n\n'
        '[mcp_servers.other] # keep me\n'
        'url = "http://127.0.0.1:9000/mcp"\n\n'
        '[[mcp_servers.extra]] # keep array table\n'
        'name = "keep-extra"\n',
      );

      final codexBefore = await installer.inspect(
        McpClientFormat.codex,
        'ackrun',
      );
      expect(codexBefore?.entryConfigured, isTrue);

      await installer.install(
        format: McpClientFormat.codex,
        clientName: 'ackrun',
        address: endpoint,
        token: newToken,
      );
      final codexMerged = await codexFile.readAsString();
      expect(codexMerged.startsWith('\uFEFF'), isFalse);
      expect(codexMerged, contains('[mcp_servers.other] # keep me'));
      expect(codexMerged, contains('url = "http://127.0.0.1:9000/mcp"'));
      expect(codexMerged, contains('[[mcp_servers.extra]] # keep array table'));
      expect(codexMerged, contains('name = "keep-extra"'));
      expect(codexMerged, contains(newToken));
      expect(codexMerged, isNot(contains(oldToken)));

      final codexInstallBackup = await File(
        '${codexFile.path}.ackwrap.bak',
      ).readAsString();
      expect(codexInstallBackup, isNot(contains(oldToken)));

      expect(
        await installer.uninstall(
          format: McpClientFormat.codex,
          clientName: 'ackrun',
        ),
        isTrue,
      );
      final codexAfter = await codexFile.readAsString();
      expect(codexAfter, contains('[mcp_servers.other] # keep me'));
      expect(codexAfter, contains('url = "http://127.0.0.1:9000/mcp"'));
      expect(codexAfter, contains('[[mcp_servers.extra]] # keep array table'));
      expect(codexAfter, contains('name = "keep-extra"'));
      expect(codexAfter, isNot(contains('ackrun')));
      expect(codexAfter, isNot(contains(newToken)));

      final codexUninstallBackup = await File(
        '${codexFile.path}.ackwrap.bak',
      ).readAsString();
      expect(codexUninstallBackup, isNot(contains(newToken)));
      expect(codexUninstallBackup, isNot(contains(oldToken)));

      // Seed Claude Code JSON with UTF-8 BOM and verify inspect/install/uninstall + backup redaction.
      final claudeFile = installer.resolveConfigFile(
        McpClientFormat.claudeCode,
      )!;
      await claudeFile.writeAsString(
        '\uFEFF${jsonEncode({
          'theme': 'dark',
          'mcpServers': {
            'other': {'url': 'http://127.0.0.1:9000/mcp'},
          },
        })}',
      );
      final claudeBefore = await installer.inspect(
        McpClientFormat.claudeCode,
        'ackrun',
      );
      expect(claudeBefore?.fileExists, isTrue);
      expect(claudeBefore?.entryConfigured, isFalse);

      await installer.install(
        format: McpClientFormat.claudeCode,
        clientName: 'ackrun',
        address: endpoint,
        token: newToken,
      );
      final claudeInstalled = await installer.inspect(
        McpClientFormat.claudeCode,
        'ackrun',
      );
      expect(claudeInstalled?.entryConfigured, isTrue);

      expect(
        await installer.uninstall(
          format: McpClientFormat.claudeCode,
          clientName: 'ackrun',
        ),
        isTrue,
      );
      final claudeDecoded =
          jsonDecode(await claudeFile.readAsString()) as Map<String, Object?>;
      expect(claudeDecoded['theme'], 'dark');
      final claudeServers = claudeDecoded['mcpServers'] as Map<String, Object?>;
      expect(claudeServers.containsKey('other'), isTrue);
      expect(claudeServers.containsKey('ackrun'), isFalse);

      final claudeUninstallBackup = await File(
        '${claudeFile.path}.ackwrap.bak',
      ).readAsString();
      expect(claudeUninstallBackup, isNot(contains(newToken)));
    },
  );

  testWidgets('changing access mode and tool profile sends policy fields', (
    tester,
  ) async {
    final fixture = _Fixture()
      ..settings = {..._on, 'access_mode': 'full', 'tool_profile': 'full'};
    await _open(tester, fixture);
    await _tap(tester, 'mcp-access-read_only');
    await _tap(tester, 'mcp-profile-compact');
    await _tap(tester, 'mcp-save');
    expect(fixture.writes, [
      {
        'enabled': true,
        'generate_token': false,
        'access_mode': 'read_only',
        'tool_profile': 'compact',
      },
    ]);
  });

  testWidgets('older MCP responses without policy use WebUI defaults', (
    tester,
  ) async {
    await _open(tester, _Fixture()..settings = _on, width: 600);
    expect(find.textContaining('后端未返回完整策略'), findsOneWidget);
    for (final button in ['mcp-access-read_only', 'mcp-profile-compact']) {
      expect(
        tester.widget<AckwrapActionButton>(_key(button)).variant,
        AckwrapButtonVariant.primary,
      );
    }
  });

  testWidgets(
    'fresh install loads read_only/compact defaults and saves policy before enabling',
    (tester) async {
      final fixture = _Fixture()
        ..settings = {
          ..._off,
          'access_mode': 'read_only',
          'tool_profile': 'compact',
        };
      await _open(tester, fixture);
      expect(find.textContaining('后端未返回完整策略'), findsNothing);
      expect(
        tester.widget<AckwrapActionButton>(_key('mcp-access-read_only')).variant,
        AckwrapButtonVariant.primary,
      );
      expect(
        tester.widget<AckwrapActionButton>(_key('mcp-profile-compact')).variant,
        AckwrapButtonVariant.primary,
      );
      await _tap(tester, 'mcp-access-control');
      await _tap(tester, 'mcp-profile-full');
      await _tap(tester, 'mcp-save');
      expect(fixture.writes, [
        {
          'enabled': false,
          'generate_token': false,
          'access_mode': 'control',
          'tool_profile': 'full',
        },
      ]);
      expect(fixture.settings['access_mode'], 'control');
      expect(fixture.settings['tool_profile'], 'full');

      // Enabling afterwards preserves the pre-saved policy without clobbering.
      await _tap(tester, 'mcp-enabled');
      await _tap(tester, 'mcp-save');
      expect(fixture.writes.last, {'enabled': true, 'generate_token': true});
      expect(fixture.settings['access_mode'], 'control');
      expect(fixture.settings['tool_profile'], 'full');
    },
  );
}

const _origin = 'http://127.0.0.1:18080';
const _off = <String, Object?>{
  'enabled': false,
  'token_configured': false,
  'endpoint_path': '/mcp',
};
final _on = {..._off, 'enabled': true, 'token_configured': true};

String _sampleToken(int index) => 'fixture-only-token-${'$index' * 24}';

Finder _key(String name) => find.byKey(ValueKey(name));

TextField _token(WidgetTester tester) => tester.widget(_key('mcp-token'));
String _status(WidgetTester tester) =>
    tester.widget<Text>(_key('mcp-status')).data!;
String _preview(WidgetTester tester) =>
    tester.widget<Text>(_key('mcp-preview')).data!;

OutlinedButton _button(WidgetTester tester, String name) => tester.widget(
  find.descendant(of: _key(name), matching: find.byType(OutlinedButton)),
);

Future<void> _tap(WidgetTester tester, String key) => _click(tester, _key(key));
Future<void> _tapText(WidgetTester tester, String text) =>
    _click(tester, find.text(text));

Future<void> _click(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _open(
  WidgetTester tester,
  _Fixture fixture, {
  double width = 1440,
  AckwrapDensity density = AckwrapDensity.compact,
  double scale = 1,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(width, 1080);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(_app(fixture, density: density, scale: scale));
  await tester.pumpAndSettle();
  expect(fixture.calls, isEmpty);
  await _tap(tester, 'settings-mcp');
}

Widget _app(
  _Fixture fixture, {
  AckwrapDensity density = AckwrapDensity.compact,
  double scale = 1,
}) => MaterialApp(
  theme: ackwrapTheme(Brightness.dark, density: density),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: AckwrapToastHost(child: child!),
  ),
  home: Scaffold(
    body: SettingsPage(
      api: fixture.api,
      endpoint: Uri.parse(_origin),
      onConnection: () {},
    ),
  ),
);

class _PreviewInstaller extends McpClientInstaller {
  int inspections = 0;

  @override
  Future<McpLocalClientStatus?> inspect(
    McpClientFormat format,
    String clientName,
  ) async {
    inspections++;
    return null;
  }
}

class _Fixture {
  var settings = _off;
  var readFails = false;
  var writeFails = false;
  var issued = 0;
  Future<void> Function()? beforeWrite;
  final calls = <String>[];
  final writes = <Map<String, Object?>>[];
  final unexpected = <String>[];

  late final api = DesktopSettingsApi((method, segments, {query, body}) async {
    final path = segments.join('/');
    if (path == 'mcp/settings' && query == null) {
      calls.add(method);
      if (method == 'GET') {
        if (readFails) throw const ApiException('fixture-secret');
        return settings;
      }
      if (body case {
        'enabled': final bool enabled,
        'generate_token': final bool generate,
      } when method == 'PUT' &&
          body.keys.every(
            (k) =>
                k == 'enabled' ||
                k == 'generate_token' ||
                k == 'access_mode' ||
                k == 'tool_profile',
          )) {
        writes.add(body);
        await beforeWrite?.call();
        settings = {
          ..._off,
          'enabled': enabled,
          'token_configured': generate || settings['token_configured'] == true,
          if (body['access_mode'] case final String mode)
            'access_mode': mode
          else if (settings['access_mode'] case final String mode)
            'access_mode': mode,
          if (body['tool_profile'] case final String profile)
            'tool_profile': profile
          else if (settings['tool_profile'] case final String profile)
            'tool_profile': profile,
        };
        final token = generate ? _sampleToken(++issued) : null;
        if (writeFails) throw const ApiException('fixture-secret');
        return {...settings, 'token': ?token};
      }
    } else if (method == 'GET') {
      switch (path) {
        case 'settings/general':
          return {'auto_start_core': true, 'geo_source': 'sagernet'};
        case 'settings/connectivity':
          return {
            'test_url': 'https://fixture.invalid',
            'interval_seconds': 300,
          };
        case 'settings/connectivity-targets':
          return <Object?>[];
        case 'settings/geoip-providers':
          return {'items': <Object?>[], 'templates': <Object?>[]};
        case 'settings/ntp':
          return {
            'enabled': false,
            'server': 'fixture.invalid',
            'server_port': 123,
            'interval': '30m',
            'detour': 'direct',
          };
      }
    }
    unexpected.add('$method $path');
    throw StateError('Unexpected fixture request');
  });
}
