import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final executable = Platform.environment['ACKWRAP_DESKTOP_TEST_BACKEND'];

  test(
    'desktop drives the real embedded core over the authenticated local API',
    () async {
      final binary = File(executable!).absolute;
      expect(await binary.exists(), isTrue, reason: 'Build the test backend');
      final root = await binary.parent.createTemp('ackwrap-desktop-');
      Process? process;
      AckwrapApi? api;
      var verified = false;
      try {
        final management = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final int managementPort = management.port;
        final int mixedPort;
        try {
          final mixed = await ServerSocket.bind(
            InternetAddress.loopbackIPv4,
            0,
          );
          mixedPort = mixed.port;
          await mixed.close();
        } finally {
          await management.close();
        }
        final data = await Directory.fromUri(
          root.uri.resolve('data/config/'),
        ).create(recursive: true);
        const configName = 'desktop-fixture.json';
        const groupName = 'Desktop / selector?#%';
        final configFile = File.fromUri(data.uri.resolve(configName));
        final configBody = jsonEncode({
          'log': {'level': 'info'},
          'inbounds': [
            {
              'type': 'mixed',
              'tag': 'desktop-test-mixed',
              'listen': '127.0.0.1',
              'listen_port': mixedPort,
            },
          ],
          'outbounds': [
            {'type': 'direct', 'tag': 'direct'},
            {'type': 'block', 'tag': 'reject'},
            {
              'type': 'selector',
              'tag': groupName,
              'outbounds': ['reject', 'direct'],
            },
          ],
          'route': {'final': groupName},
        });
        final random = Random.secure();
        final token = base64UrlEncode(
          List<int>.generate(24, (_) => random.nextInt(256)),
        );
        process = await Process.start(
          binary.path,
          const [],
          workingDirectory: root.path,
          includeParentEnvironment: false,
          environment: {
            for (final entry in Platform.environment.entries)
              if (!entry.key.toUpperCase().startsWith('ACKWRAP_'))
                entry.key: entry.value,
            'ACKWRAP_LISTEN_ADDR': '127.0.0.1:$managementPort',
            'ACKWRAP_API_TOKEN': token,
            'ACKWRAP_DATA_DIR': Directory.fromUri(
              root.uri.resolve('data/'),
            ).path,
          },
        );
        unawaited(process.stdout.drain<void>());
        final listening = Completer<void>();
        final autoStartSkipped = Completer<void>();
        final marker = '[main] starting server on 127.0.0.1:$managementPort';
        unawaited(
          process.stderr
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .forEach((line) {
                if (line.endsWith(marker) && !listening.isCompleted) {
                  listening.complete();
                }
                if (!autoStartSkipped.isCompleted &&
                    (line.endsWith(
                          '[core.auto_start] skipping auto-start because no active config exists',
                        ) ||
                        line.contains('[core.autostart]'))) {
                  autoStartSkipped.complete();
                }
              }),
        );
        // The child writes this only after net.Listen succeeded. Do not send
        // even the fixture's token to a process that won the port race.
        await Future.any<void>([
          Future.wait([listening.future, autoStartSkipped.future]),
          process.exitCode.then((code) {
            throw StateError('Test backend did not bind the port (exit $code)');
          }),
        ]).timeout(const Duration(seconds: 15));
        final base = Uri.parse('http://127.0.0.1:$managementPort');
        api = AckwrapApi(baseUri: base, token: token);
        final runtime = await api.getRuntime();
        expect(runtime.coreMode, 'embedded');
        expect(runtime.platform, Platform.operatingSystem);
        expect(runtime.status, 'no_config');
        // Let startup check the empty data directory before adding a fixture.
        // It cannot race the explicit Start request by auto-starting this core.
        await configFile.writeAsString(configBody);
        final config = await api.getConfig();
        expect(config.fileName, configName);
        verified = true;

        final unauthorized = AckwrapApi(baseUri: base);
        try {
          await expectLater(
            unauthorized.getRuntime(),
            throwsA(
              isA<ApiException>().having(
                (e) => e.statusCode,
                'HTTP status',
                401,
              ),
            ),
          );
        } finally {
          unauthorized.close();
        }
        await api
            .events()
            .firstWhere((event) => event.type == 'runtime.status')
            .timeout(const Duration(seconds: 10));

        await api.runCoreAction(CoreAction.start);
        final running = await api.getRuntime();
        expect(running.isRunning, isTrue);
        expect(running.proxyPort, mixedPort);

        final group = (await api.getGroups()).singleWhere(
          (group) => group.name == groupName,
        );
        expect(group.isSelectable, isTrue);
        expect(group.members, containsAll(['direct', 'reject']));
        await api.selectProxy(groupName, 'direct');
        expect(
          (await api.getGroups())
              .singleWhere((group) => group.name == groupName)
              .selected,
          'direct',
        );

        await api.runCoreAction(CoreAction.reload);
        expect((await api.getRuntime()).isRunning, isTrue);
        expect(await api.getLogs(LogSource.core), isNotEmpty);
        expect(await api.getLogs(LogSource.app), isNotEmpty);
        await api.runCoreAction(CoreAction.stop);
        expect((await api.getRuntime()).status, 'stopped');
        await api.runCoreAction(CoreAction.reload);
        expect((await api.getRuntime()).status, 'stopped');
        verified = false;
      } finally {
        try {
          if (verified) {
            await api!
                .runCoreAction(CoreAction.stop)
                .timeout(const Duration(seconds: 10));
          }
        } on Exception {
          // Only a temporary loopback-only Mixed configuration was running.
        } finally {
          api?.close();
          process?.kill();
          if (process != null) {
            await process.exitCode.timeout(const Duration(seconds: 10));
          }
          await root.delete(recursive: true);
        }
      }
    },
    skip: executable == null
        ? 'Set ACKWRAP_DESKTOP_TEST_BACKEND to a locally built test executable'
        : false,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
