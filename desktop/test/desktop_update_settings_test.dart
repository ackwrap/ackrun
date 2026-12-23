import 'dart:async';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/desktop_settings_api.dart';
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_desktop/ui/settings_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    '1024 px cards and 640 px version tiles use separate breakpoints',
    (tester) async {
      final fixture = _Fixture();
      await _open(tester, fixture, const Size(1024, 1000));
      expect(tester.getSize(_version), tester.getSize(_preferences));
      expect(
        tester.getTopLeft(_preferences).dx - tester.getTopRight(_version).dx,
        16,
      );
      expect(
        tester.getTopLeft(_preferences).dy,
        tester.getTopLeft(_version).dy,
      );
      expect(
        tester.getBottomLeft(_preferences).dy - tester.getBottomLeft(_save).dy,
        21,
      );
      expect(tester.getSize(_key('update-acceleration')).height, 34);
      expect(tester.getSize(_check), const Size(102, 32));
      expect(tester.getSize(_save), const Size(104, 28));

      await _tap(tester, _check);
      for (final width in [1023.0, 640.0, 637.0, 365.0]) {
        tester.view.physicalSize = Size(width, 1000);
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(_preferences).dx,
          tester.getTopLeft(_version).dx,
        );
        expect(
          tester.getTopLeft(_preferences).dy -
              tester.getBottomLeft(_version).dy,
          16,
        );
        final left = _key('update-current-version');
        final right = _key('update-latest-version');
        if (width >= 640) {
          expect(tester.getTopLeft(right).dy, tester.getTopLeft(left).dy);
          expect(tester.getTopLeft(right).dx - tester.getTopRight(left).dx, 12);
        } else {
          expect(tester.getTopLeft(right).dx, tester.getTopLeft(left).dx);
          expect(
            tester.getTopLeft(right).dy - tester.getBottomLeft(left).dy,
            12,
          );
        }
        expect(_state(tester), '发现新版本');
      }
      expect(
        fixture.updateCalls,
        containsAll(['GET settings/update', 'GET app/update/status']),
      );
      expect(
        fixture.updateCalls.where((call) => call == 'GET app/update'),
        hasLength(1),
      );
      expect(fixture.writes, isEmpty);
    },
  );

  testWidgets(
    'ready status does not check; Enter requests release metadata once',
    (tester) async {
      final gate = Completer<void>();
      final fixture = _Fixture()..onCheck = () => gate.future;
      await _open(tester, fixture);
      expect(_state(tester), '尚未检查');
      expect(find.text('v1.2.3'), findsOneWidget);
      expect(find.text('v--'), findsOneWidget);
      expect(
        fixture.updateCalls,
        unorderedEquals(['GET app/update/status', 'GET settings/update']),
      );
      tester
          .widget<OutlinedButton>(
            find.descendant(of: _check, matching: find.byType(OutlinedButton)),
          )
          .focusNode!
          .requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(_state(tester), '正在检查');
      expect(_enabled(tester, _check), isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      gate.complete();
      await tester.pumpAndSettle();
      expect(_state(tester), '发现新版本');
      expect(
        fixture.updateCalls.where((call) => call == 'GET app/update'),
        hasLength(1),
      );
      expect(find.text('v1.2.4'), findsOneWidget);
      expect(find.text('linux / arm64'), findsOneWidget);
      expect(_enabled(tester, _key('update-install')), isTrue);
      expect(fixture.writes, isEmpty);
    },
  );

  testWidgets('unsupported, current and failed checks are distinct', (
    tester,
  ) async {
    final fixture = _Fixture()
      ..release['can_install'] = false
      ..release['message'] = '自动安装目前仅支持 OpenWrt';
    await _open(tester, fixture);
    await _tap(tester, _check);
    expect(_state(tester), '不可在线安装');
    expect(find.text('自动安装目前仅支持 OpenWrt'), findsOneWidget);
    expect(_enabled(tester, _key('update-install')), isFalse);
    fixture.onCheck = () async =>
        throw const ApiException('private fixture detail');
    await _tap(tester, _check);
    expect(_state(tester), '检查失败');
    expect(find.text('无法检查更新，请重试。'), findsOneWidget);
    expect(find.textContaining('private fixture detail'), findsNothing);
    expect(_key('update-install'), findsNothing);
    fixture.onCheck = null;
    fixture.release
      ..['latest_version'] = '1.2.3'
      ..['update_available'] = false
      ..['message'] = '当前已是最新版本';
    await _tap(tester, _check);
    expect(_state(tester), '检查完成');
    expect(find.text('当前已是最新版本'), findsOneWidget);
    expect(_key('update-install'), findsNothing);
    expect(fixture.writes, isEmpty);
  });

  for (final (platform, extension, width) in [
    ('windows', 'exe', 1024.0),
    ('darwin', 'pkg', 480.0),
    ('linux', 'deb', 1024.0),
    ('linux', 'rpm', 480.0),
  ]) {
    testWidgets('warn before closing the panel for $extension', (tester) async {
      final fixture = _Fixture()
        ..release['platform'] = platform
        ..release['asset_name'] = 'ackwrap_1.2.4.$extension';
      await _open(tester, fixture, Size(width, 850));
      await _tap(tester, _check);
      await _tap(tester, _key('update-install'));
      expect(find.text(strings.appUpdateConfirmBodyDesktop), findsOneWidget);
      await _tap(
        tester,
        find.widgetWithText(AckwrapActionButton, strings.cancel),
      );
      expect(fixture.updateCalls, isNot(contains('POST app/update')));
    });
  }

  for (final width in [390.0, 1160.0]) {
    testWidgets('a stalled Windows update can be dismissed at $width px', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = Size(width, 850);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = _Fixture()
        ..release['platform'] = 'windows'
        ..release['architecture'] = 'amd64'
        ..release['updating'] = true
        ..status['updating'] = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: ackwrapTheme(Brightness.dark),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => AppUpdateDialog(api: fixture.api),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await _tap(tester, find.text('Open'));
      expect(find.textContaining('OpenWrt'), findsNothing);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 88));
      await tester.pumpAndSettle();
      expect(find.text(strings.appUpdateDelayed), findsOneWidget);
      expect(_enabled(tester, _check), isFalse);
      await _tap(
        tester,
        find.widgetWithText(AckwrapActionButton, strings.close),
      );
      expect(find.byType(AppUpdateDialog), findsNothing);
      final calls = fixture.updateCalls.length;
      await tester.pump(const Duration(seconds: 6));
      expect(fixture.updateCalls, hasLength(calls));
      expect(fixture.updateCalls, isNot(contains('POST app/update')));
    });
  }

  testWidgets(
    'Linux without an asset keeps its local version and desktop label offline',
    (tester) async {
      final fixture = _Fixture();
      fixture.status.addAll({
        'platform': 'linux',
        'architecture': 'amd64',
        'package_type': 'desktop',
      });
      fixture.release.addAll({
        ...fixture.status,
        'update_available': false,
        'can_install': false,
      });
      await _open(tester, fixture);
      expect(find.text('linux / amd64'), findsOneWidget);
      await _tap(tester, _check);
      expect(find.text(strings.appUpdateSubtitleDesktop), findsOneWidget);
      fixture.onCheck = () async => throw const ApiException('offline');
      await _tap(tester, _check);
      expect(find.text('v1.2.3'), findsOneWidget);
      expect(find.text(strings.appUpdateSubtitleDesktop), findsOneWidget);
      expect(find.textContaining('OpenWrt'), findsNothing);
    },
  );

  testWidgets(
    'version conflict unlocks checking and never retries installation',
    (tester) async {
      final fixture = _Fixture()
        ..onInstall = () async => throw const ApiException(
          'changed',
          statusCode: 409,
          code: 'APP_UPDATE_VERSION_CHANGED',
        );
      await _open(tester, fixture);
      await _tap(tester, _check);
      await _tap(tester, _key('update-install'));
      await _tap(tester, _key('update-confirm-install'));
      expect(find.text(strings.updateVersionChanged), findsOneWidget);
      expect(_enabled(tester, _check), isTrue);
      expect(
        fixture.updateCalls.where((call) => call == 'POST app/update'),
        hasLength(1),
      );
    },
  );

  testWidgets('a long update stays single-flight and can still finish', (
    tester,
  ) async {
    final fixture = _Fixture()..release['platform'] = 'windows';
    await _open(tester, fixture);
    await _tap(tester, _check);
    await _tap(tester, _key('update-install'));
    await _tap(tester, _key('update-confirm-install'));
    fixture.status['updating'] = true;
    for (var i = 0; i < 31; i++) {
      await tester.pump(const Duration(seconds: 3));
    }
    expect(find.text(strings.appUpdateDelayed), findsOneWidget);
    expect(_enabled(tester, _check), isFalse);
    fixture.status
      ..['updating'] = false
      ..['current_version'] = '1.2.4';
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text(strings.appUpdateVerified), findsOneWidget);
    expect(
      fixture.updateCalls.where((call) => call == 'POST app/update'),
      hasLength(1),
    );
  });

  testWidgets(
    'Windows script milestones use colon offsets and redact arbitrary text',
    (tester) async {
      const stage = '[2026-12-23T10:26:44+08:00] Installation script started';
      const failed =
          '[2026-12-23T10:26:50-07:00] Installation failed with exit code: 10';
      final fixture = _Fixture()
        ..status['install_log'] = '$stage\r\n$failed\r\n$stage private detail';
      await _open(tester, fixture);
      expect(find.textContaining(stage), findsOneWidget);
      expect(find.textContaining(failed), findsOneWidget);
      expect(find.textContaining('private detail'), findsNothing);
    },
  );

  testWidgets('confirmed update waits for the restarted backend version', (
    tester,
  ) async {
    final request = Completer<void>();
    final fixture = _Fixture()..onInstall = () => request.future;
    await _open(tester, fixture, const Size(480, 850));
    await _tap(tester, _check);
    await _tap(tester, _key('update-install'));
    expect(find.text(strings.appUpdateConfirmBody), findsOneWidget);
    await _tap(
      tester,
      find.widgetWithText(AckwrapActionButton, strings.cancel),
    );
    expect(fixture.updateCalls, isNot(contains('POST app/update')));

    await _tap(tester, _key('update-install'));
    await _tap(tester, _key('update-confirm-install'));
    expect(_state(tester), strings.installing);
    expect(_enabled(tester, _check), isFalse);
    expect(_key('update-install'), findsNothing);
    expect(
      fixture.updateCalls.where((call) => call == 'POST app/update'),
      hasLength(1),
    );

    fixture.status['updating'] = true;
    request.complete();
    await tester.pumpAndSettle();
    fixture.onStatus = () async => throw const ApiException('synthetic outage');
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(_state(tester), strings.installing);
    expect(find.text(strings.itNotPossibleToReadInstallation), findsOneWidget);

    fixture.onStatus = null;
    fixture.status
      ..['updating'] = false
      ..['current_version'] = '1.2.4';
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(_state(tester), strings.updated2);
    expect(find.text(strings.appUpdateVerified), findsOneWidget);
    expect(find.text('v1.2.4'), findsOneWidget);
    expect(_enabled(tester, _check), isTrue);
    expect(
      fixture.updateCalls.where((call) => call == 'POST app/update'),
      hasLength(1),
    );
  });

  testWidgets('English updates translate status and preserve safe log lines', (
    tester,
  ) async {
    initializeDesktopLanguage(const [Locale('en')]);
    addTearDown(() => initializeDesktopLanguage(const [Locale('zh')]));
    const milestone = '[2026-11-26T12:00:00+0800] 后台安装进程已启动';
    const failure = '[2026-11-26T12:00:00+0800] 安装失败，退出码: 12';
    const privateDetail = 'synthetic private detail';
    final fixture = _Fixture()
      ..release['can_install'] = false
      ..release['message'] = '自动安装目前仅支持 OpenWrt'
      ..status['install_log'] = '$milestone\n$failure\n$privateDetail';
    await _open(tester, fixture);
    expect(find.textContaining(milestone), findsOneWidget);
    expect(find.textContaining(failure), findsOneWidget);
    expect(
      find.textContaining('Some installation log lines are hidden'),
      findsOneWidget,
    );
    expect(find.textContaining(privateDetail), findsNothing);
    await _tap(tester, _check);
    expect(
      find.text('Automatic installation is only available on OpenWrt.'),
      findsOneWidget,
    );
    expect(fixture.writes, isEmpty);
  });

  testWidgets('only observes an existing installation, with bounded safe logs', (
    tester,
  ) async {
    final fixture = _Fixture()
      ..status['updating'] = true
      ..status['install_log'] =
          '[2026-11-26T12:00:00+0800] 后台安装进程已启动\n'
          'private fixture detail https://mirror.fixture.invalid/?token=hide-fixture';
    await _open(tester, fixture);
    expect(_state(tester), '正在安装');
    expect(_enabled(tester, _check), isFalse);
    expect(find.textContaining('后台安装进程已启动'), findsOneWidget);
    expect(find.textContaining('部分安装日志已隐藏'), findsOneWidget);
    expect(find.textContaining('hide-fixture'), findsNothing);

    fixture.onStatus = () async =>
        throw const ApiException('private fixture detail');
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法读取安装进度，将继续读取。'), findsOneWidget);
    expect(_state(tester), '正在安装');
    fixture.onStatus = null;
    fixture.status['updating'] = false;
    fixture.status['update_error'] = 'private fixture detail';
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(_state(tester), '安装失败');
    expect(_enabled(tester, _check), isTrue);
    expect(find.textContaining('private fixture detail'), findsNothing);
    await tester.pump(const Duration(seconds: 9));
    expect(
      fixture.updateCalls.where((call) => call == 'GET app/update/status'),
      hasLength(3),
    );
    expect(fixture.updateCalls, isNot(contains('GET app/update')));
    expect(fixture.writes, isEmpty);
  });

  testWidgets('release notes only copy a verified official release-page link', (
    tester,
  ) async {
    final clipboard = <Object?>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clipboard.add(call.arguments);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final fixture = _Fixture();
    await _open(tester, fixture);
    await _tap(tester, _check);
    expect(clipboard, isEmpty);
    await _tap(tester, _key('update-copy-notes'));
    expect(clipboard, [
      {'text': _officialUrl},
    ]);
    for (final url in [
      'https://example.invalid/ackwrap/ackrun/releases/tag/v1.2.4',
      'https://github.com/ackwrap/ackrun/releases/download/v1.2.4/file.ipk',
      '$_officialUrl?token=fixture',
    ]) {
      fixture.release['release_url'] = url;
      await _tap(tester, _check);
      expect(_key('update-copy-notes'), findsNothing);
    }
    expect(clipboard, hasLength(1));
  });

  testWidgets(
    'custom mirror is validated and saved only to the settings route',
    (tester) async {
      final fixture = _Fixture();
      await _open(tester, fixture);
      await _tap(tester, _key('update-acceleration'));
      await _tap(tester, find.text('自定义镜像').last);
      const draft = 'https://updates.fixture.invalid/mirror/';
      await tester.enterText(_mirror, 'https://user:fixture@example.invalid/');
      await _tap(tester, _save);
      expect(find.textContaining('不含账号密码'), findsOneWidget);
      expect(fixture.writes, isEmpty);
      await tester.enterText(_mirror, draft);
      expect(fixture.writes, isEmpty);
      await _tap(tester, _save);
      expect(fixture.writes.single, {
        'acceleration': 'custom',
        'custom_mirror_url': draft,
      });
      expect(fixture.updateCalls.skip(2), [
        'GET settings/update',
        'PUT settings/update',
        'GET settings/update',
      ]);
      expect(find.text('更新代理设置已保存'), findsOneWidget);
      expect(tester.widget<TextField>(_mirror).controller!.text, isEmpty);
      expect(find.text('已保存地址，留空保留'), findsOneWidget);
      expect(find.textContaining(draft), findsNothing);
    },
  );

  testWidgets(
    'switching acceleration keeps the saved mirror hidden and intact',
    (tester) async {
      const existing =
          'https://updates.fixture.invalid/saved-mirror?token=fixture-only';
      final fixture = _Fixture()
        ..preferences['acceleration'] = 'custom'
        ..preferences['custom_mirror_url'] = existing;
      await _open(tester, fixture);
      expect(tester.widget<TextField>(_mirror).controller!.text, isEmpty);
      expect(find.textContaining(existing), findsNothing);
      await _tap(tester, _key('update-acceleration'));
      await _tap(tester, find.text('不使用镜像').last);
      await _tap(tester, _save);
      expect(fixture.writes.single, {
        'acceleration': '',
        'custom_mirror_url': existing,
      });
      expect(find.textContaining(existing), findsNothing);
    },
  );

  testWidgets('stale settings and failed readback disable another save', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _open(tester, fixture);
    await _tap(tester, _key('update-acceleration'));
    await _tap(tester, find.text('https://ghfast.top/').last);
    fixture.preferences['acceleration'] = 'ghproxy_vip';
    await _tap(tester, _save);
    expect(fixture.writes, isEmpty);
    expect(find.textContaining('后端更新设置已变化'), findsOneWidget);
    expect(_enabled(tester, _save), isFalse);
    await _tap(tester, find.text('重新读取'));
    await _tap(tester, _key('update-acceleration'));
    await _tap(tester, find.text('不使用镜像').last);
    fixture.onPreferencesRead = () async {
      if (fixture.writes.isNotEmpty) {
        throw const ApiException('fixture backend error');
      }
    };
    await _tap(tester, _save);
    expect(fixture.writes, hasLength(1));
    expect(_enabled(tester, _save), isFalse);
    expect(find.text('更新代理设置已保存'), findsNothing);
    expect(find.textContaining('无法核验保存结果'), findsOneWidget);
  });

  testWidgets(
    'a replaced connection ignores a late check and cannot write old drafts',
    (tester) async {
      final blocked = Completer<void>();
      final fixture = _Fixture()..onCheck = () => blocked.future;
      await _open(tester, fixture);
      await _tap(tester, _check);
      expect(_state(tester), '正在检查');
      await _tap(tester, _key('update-acceleration'));
      await _tap(tester, find.text('https://ghfast.top/').last);
      fixture.onPreferencesRead = () => blocked.future;
      await _tap(tester, _save);
      final replacement = _Fixture();
      await tester.pumpWidget(_app(replacement));
      await tester.pumpAndSettle();
      blocked.complete();
      await tester.pumpAndSettle();
      expect(_state(tester), '尚未检查');
      expect(_key('update-install'), findsNothing);
      expect(find.text('不使用镜像'), findsOneWidget);
      expect(fixture.writes, isEmpty);
      expect(replacement.writes, isEmpty);
    },
  );

  testWidgets('maps English backend status notes and install log milestones', (
    tester,
  ) async {
    final fixture = _Fixture();
    await _open(tester, fixture);
    final cases = <(String, bool, String)>[
      (
        'Version comparison is unavailable for development builds',
        false,
        strings.currentlyBuildingBeingDevelopedAndVersion,
      ),
      (
        'You are running the latest version',
        false,
        strings.currentVersionLatest,
      ),
      (
        'No update package is available for this platform or architecture',
        true,
        strings.currentSystemOrArchitectureHasNot,
      ),
      (
        'Automatic installation requires opkg',
        true,
        strings.okgNotFoundCannotAutomaticallyInstall,
      ),
      (
        'The latest release has no OpenWrt IPK for this architecture',
        true,
        strings.openwrtIpkOfLatestVersionMissing,
      ),
      (
        'The update requires a valid SHA-256 checksum',
        true,
        strings.latestPackageLacksValidSha256,
      ),
      (
        'The update package has an invalid size or download URL',
        true,
        strings.sizeOrDownloadAddressOfLatest,
      ),
      (
        'Automatic updates are unavailable on mobile; install the latest package from GitHub Releases',
        true,
        '移动端不支持自动更新，请从 GitHub Releases 安装最新安装包',
      ),
    ];
    for (final (wire, available, expected) in cases) {
      fixture.release
        ..['update_available'] = available
        ..['can_install'] = false
        ..['message'] = wire
        ..['install_log'] =
            '[2026-11-25T14:30:00+0000] Start checking for updates\n'
            '[2026-11-25T14:30:03+0000] Android system installer opened\n'
            '[2026-11-25T14:30:05+0000] Installation failed with exit code: 2';
      await _tap(tester, _check);
      expect(find.text(expected), findsOneWidget);
    }
    expect(find.textContaining('Start checking for updates'), findsOneWidget);
    expect(
      find.textContaining('Android system installer opened'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Installation failed with exit code: 2'),
      findsOneWidget,
    );
  });
}

Finder _key(String key) => find.byKey(ValueKey(key));
Finder get _version => _key('update-version-card');
Finder get _preferences => _key('update-preferences-card');
Finder get _check => _key('update-check');
Finder get _save => _key('update-save');
Finder get _mirror => find.descendant(
  of: _key('update-custom-mirror'),
  matching: find.byType(TextField),
);

String _state(WidgetTester tester) =>
    tester.widget<Text>(_key('update-state')).data!;

bool _enabled(WidgetTester tester, Finder finder) =>
    tester.widget<AckwrapActionButton>(finder).onPressed != null;

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _open(
  WidgetTester tester,
  _Fixture fixture, [
  Size size = const Size(1440, 860),
]) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(_app(fixture));
  await tester.pumpAndSettle();
  await _tap(tester, _key('settings-update'));
}

Widget _app(_Fixture fixture) => MaterialApp(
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
        ),
      ),
    ),
  ),
);

const _officialUrl =
    'https://github.com/ackwrap/ackrun/releases/tag/v1.2.4-fixture';

class _Fixture {
  final status = <String, Object?>{
    'current_version': '1.2.3',
    'updating': false,
  };
  final release = <String, Object?>{
    'current_version': '1.2.3',
    'latest_version': '1.2.4',
    'update_available': true,
    'can_install': true,
    'platform': 'linux',
    'architecture': 'arm64',
    'release_url': _officialUrl,
    'published_at': '2026-11-25T14:30:00Z',
    'message': '发现新版本，可以自动更新',
    'updating': false,
  };
  var preferences = <String, Object?>{
    'acceleration': '',
    'custom_mirror_url': '',
  };
  final updateCalls = <String>[];
  final writes = <Map<String, Object?>>[];
  Future<void> Function()? onCheck, onStatus, onInstall, onPreferencesRead;

  late final api = DesktopSettingsApi((method, path, {query, body}) async {
    final route = path.join('/');
    if (!{
      'app/update/status',
      'app/update',
      'settings/update',
    }.contains(route)) {
      throw const ApiException('unavailable fixture setting');
    }
    final request = '$method $route';
    updateCalls.add(request);
    switch (request) {
      case 'GET app/update/status':
        await onStatus?.call();
        return {...status};
      case 'GET app/update':
        await onCheck?.call();
        return {...release};
      case 'POST app/update':
        expect(body, {'expected_version': release['latest_version']});
        await onInstall?.call();
        return {'success': true, 'version': release['latest_version']};
      case 'GET settings/update':
        await onPreferencesRead?.call();
        return {...preferences};
      case 'PUT settings/update':
        writes.add(body!);
        preferences = {...body};
        return {'success': true};
      default:
        fail('Unexpected update operation: $request');
    }
  });
}
