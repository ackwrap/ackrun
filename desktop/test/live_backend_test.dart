import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/desktop_settings_api.dart';
import 'package:ackwrap_desktop/dns_api.dart';
import 'package:ackwrap_desktop/library_node_actions.dart';
import 'package:ackwrap_desktop/library_options_api.dart';
import 'package:ackwrap_desktop/management_api.dart';
import 'package:ackwrap_desktop/node_groups_api.dart';
import 'package:ackwrap_desktop/routing_api.dart';
import 'package:ackwrap_desktop/source_filter_rules_api.dart';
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
        final usage = await api.getUsage();
        expect(usage.monthlyBytes, 0);
        expect(usage.subscriptionBytes, 0);
        final settings = DesktopSettingsApi(api.workspaceRequest);
        final cache = await settings.getExperimentalSettings();
        final changedCache = cache.withCache(
          cacheEnabled: true,
          storeFakeIp: cache.storeFakeIp,
          storeDns: !cache.storeDns,
        );
        await settings.setExperimentalSettings(changedCache);
        expect(
          (await settings.getExperimentalSettings()).sameValues(changedCache),
          isTrue,
        );
        await settings.setExperimentalSettings(cache);
        // No applied configuration exists yet. Mixed settings can be
        // persisted and read back without applying a real network path.
        const disabledAuth = (username: '', password: '');
        expect(await settings.getMixedAuth(), disabledAuth);
        const auth = (username: 'fixture-user', password: 'synthetic-only');
        expect(await settings.saveMixedAuth(auth), auth);
        expect(await settings.getMixedAuth(), auth);
        expect(await settings.saveMixedAuth(disabledAuth), disabledAuth);
        final connectivity = await settings.getConnectivitySettings();
        expect(
          connectivity.targets.where((row) => row.url == connectivity.url),
          isNotEmpty,
        );
        // Disabled metadata only: never save an active URLTest or run a probe.
        await settings.putConnectivityTarget(
          name: 'Disabled desktop fixture',
          url: 'https://connectivity.example.test',
          enabled: false,
        );
        final target = (await settings.getConnectivitySettings()).targets
            .singleWhere((row) => row.name == 'Disabled desktop fixture');
        expect(target.enabled, isFalse);
        await settings.deleteConnectivityTarget(target.id);
        expect(
          (await settings.getConnectivitySettings()).targets.map(
            (row) => row.id,
          ),
          isNot(contains(target.id)),
        );
        final geoCatalog = await settings.getGeoProviders();
        expect(geoCatalog.providers.any((row) => row.builtin), isTrue);
        await settings.putGeoProvider((
          name: 'Disabled Geo fixture',
          template: 'custom',
          url: 'https://geo.example.test/{ip}',
          ipParameter: '',
          mapping: const {'country': 'data.country'},
          enabled: false,
          isDefault: false,
        ));
        final provider = (await settings.getGeoProviders()).providers
            .singleWhere((row) => row.settings.name == 'Disabled Geo fixture');
        expect(provider.settings.enabled, isFalse);
        await settings.deleteGeoProvider(provider.id);
        expect(
          (await settings.getGeoProviders()).providers.map((row) => row.id),
          isNot(contains(provider.id)),
        );
        final general = await settings.getCoreAndGeoSettings();
        await settings.setAutoStartCore(!general.autoStart);
        expect(await settings.getCoreAndGeoSettings(), (
          autoStart: !general.autoStart,
          source: general.source,
        ));
        final schedule = await settings.getRestartSchedule();
        final off = (
          mode: RestartMode.off,
          time: schedule.time,
          weekday: schedule.weekday,
        );
        expect(await settings.setRestartSchedule(off), off);
        expect(await settings.getRestartSchedule(), off);
        await settings.setNtp((
          enabled: false,
          server: '127.0.0.1',
          port: 123,
          interval: '30m',
          detour: 'direct',
        ));
        expect((await settings.getNtp()).enabled, isFalse);
        await api.setInboundMode('mixed');
        expect(await api.getInboundMode(), 'mixed');
        await api.setProxyMode('direct');
        expect(await api.getProxyMode(), 'direct');
        // Let startup check the empty data directory before adding a fixture.
        // It cannot race the explicit Start request by auto-starting this core.
        final secret = base64UrlEncode(utf8.encode('aes-128-gcm:fixture'));
        final input = 'ss://$secret@127.0.0.1:61234#Desktop-Local-Fixture';
        expect((await api.previewNodeImport(input)).items, [
          (name: 'Desktop-Local-Fixture', protocol: 'shadowsocks'),
        ]);
        final yaml = '''
proxies:
  - name: Test YAML
    type: socks5
    server: 127.0.0.1
    port: 61236
''';
        final json = jsonEncode({
          'outbounds': [
            {
              'type': 'socks',
              'tag': 'Test JSON',
              'server': '127.0.0.1',
              'server_port': 61236,
            },
          ],
        });
        expect(
          (await api.previewNodeImport(yaml)).items.single.name,
          'Test YAML',
        );
        expect(
          (await api.previewNodeImport(json)).items.single.name,
          'Test JSON',
        );
        expect(await api.listSubscriptions(), isEmpty); // Preview never writes.
        final firstImport = await api.importNodes(input);
        expect(firstImport.imported, 1);
        final localId = firstImport.subscriptionId;
        // Wait for the actual publication, not just a successful import.
        // A reconnect also receives the last reconciliation state.
        await api
            .events()
            .firstWhere(
              (event) =>
                  event.type == 'config.reconcile' &&
                  event.reconcile?['status'] == 'succeeded' &&
                  event.reconcile?['stopped'] == true,
            )
            .timeout(const Duration(seconds: 15));
        expect((await api.getConfig()).fileName, 'config.json');
        await api.generateDefaultConfig();
        expect((await api.getConfig()).fileName, 'config.json');
        expect((await api.getRuntime()).isRunning, isFalse);
        await configFile.writeAsString(configBody);
        await api.selectConfig(configName);
        final config = await api.getConfig();
        expect(config.fileName, configName);
        expect(
          (await api.listConfigFiles()).singleWhere((file) => file.active).name,
          configName,
        );
        await api.backupConfig();
        final backup = (await api.listConfigBackups()).single;
        expect(backup.configName, configName);
        expect(backup.sizeBytes, utf8.encode(configBody).length);
        expect((await api.listConfigBackups()).single, backup);
        const alternate = 'alternate-fixture.json';
        final otherFile = File.fromUri(data.uri.resolve(alternate));
        await otherFile.writeAsString(
          configBody.replaceFirst('"info"', '"warn"'),
        );
        await api.selectConfig(alternate);
        await configFile.delete();
        final beforeRestore = await api.getRuntime();
        expect(beforeRestore.isRunning, isFalse);
        expect((await api.getConfig()).fileName, alternate);
        await api.restoreLatestConfigBackup();
        expect(
          (await api.listConfigFiles()).singleWhere((file) => file.active).name,
          configName,
        );
        expect(await configFile.readAsString() == configBody, isTrue);
        expect((await api.getRuntime()).status, beforeRestore.status);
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

        // Selecting a candidate never replaces the automatic snapshot on boot.
        await api.runCoreAction(CoreAction.reload);
        expect((await api.getRuntime()).isRunning, isFalse);
        await api.runCoreAction(CoreAction.start);
        final running = await api.getRuntime();
        expect(running.isRunning, isTrue);
        expect(running.proxyPort, mixedPort);
        final rate = await api.traffic().first.timeout(
          const Duration(seconds: 10),
        );
        expect(rate.up, greaterThanOrEqualTo(0));
        expect(rate.down, greaterThanOrEqualTo(0));
        final activity = await api.getConnections();
        expect(activity.activeCount, 0);
        expect(activity.flows, isEmpty);
        expect(activity.memoryBytes, greaterThan(0));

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
        await api.runCoreAction(CoreAction.restart);
        expect((await api.getRuntime()).isRunning, isTrue);
        expect(await api.getLogs(LogSource.core), isNotEmpty);
        expect(await api.getLogs(LogSource.app), isNotEmpty);
        await api.runCoreAction(CoreAction.stop);
        expect((await api.getRuntime()).status, 'stopped');
        await api.clearLogs(LogSource.core);
        expect(await api.getLogs(LogSource.core), isEmpty);
        expect(await api.getLogs(LogSource.app), isNotEmpty);
        await api.runCoreAction(CoreAction.reload);
        expect((await api.getRuntime()).status, 'stopped');
        verified = false;

        final secondImport = await api.importNodes(input);
        expect(secondImport.subscriptionId, localId);
        final library = LibraryOptionsApi(api.workspaceRequest);
        final source = (await library.listSubscriptions()).single;
        expect(source.id, localId);
        expect(source.isManual, isTrue);
        expect(source.nodeCount, 1);
        expect((await library.listNodes(subscriptionId: localId)).total, 1);
        final nodes = await api.listNodes(keyword: 'Desktop-Local-Fixture');
        expect(nodes.total, 1);
        final node = nodes.items.single;
        await api.setNodeEnabled(node.uid, false);
        expect(
          (await api.listNodes(
            keyword: 'Desktop-Local-Fixture',
          )).items.single.enabled,
          isFalse,
        );
        final listed = (await library.listNodes()).items.single as LibraryNode;
        final share = await library.nodeInspections.share(listed.id!);
        expect(share.startsWith('ss://'), isTrue);
        await api.setNodeEnabled(node.uid, true);
        final groupDraft = (
          name: 'Desktop manual group',
          kind: NodeGroupKind.selector,
          enabled: true,
          protocols: <String>{'trojan'},
          subscriptions: <String>{},
          include: '',
          exclude: '',
          fixedNodes: {node.uid},
          tolerance: 100,
        );
        final nodeGroups = library.nodeGroups;
        await nodeGroups.save(groupDraft);
        var customGroup = (await nodeGroups.list()).singleWhere(
          (item) => item.values.name == groupDraft.name,
        );
        expect(
          customGroup.count,
          1,
        ); // Fixed UID overrides the non-matching protocol.
        expect((await nodeGroups.preview(customGroup)).single.uid, node.uid);
        await nodeGroups.save((
          name: 'Renamed Desktop manual group',
          kind: groupDraft.kind,
          enabled: groupDraft.enabled,
          protocols: groupDraft.protocols,
          subscriptions: groupDraft.subscriptions,
          include: groupDraft.include,
          exclude: groupDraft.exclude,
          fixedNodes: groupDraft.fixedNodes,
          tolerance: groupDraft.tolerance,
        ), original: customGroup);
        customGroup = (await nodeGroups.list()).singleWhere(
          (item) => item.id == customGroup.id,
        );
        expect(customGroup.values.name, 'Renamed Desktop manual group');
        await nodeGroups.remove({customGroup.id});
        expect(
          (await nodeGroups.list()).any((item) => item.id == customGroup.id),
          isFalse,
        );
        await api.setNodeEnabled(node.uid, false);
        expect((await library.getNodeFacets()).total, 1);
        expect(
          (await library.listNodes(enabled: false)).items.single.uid,
          node.uid,
        );
        expect((await library.listNodes(enabled: true)).total, 0);
        expect(
          await library.nodeActions.rename(
            NodeSelection.ids([node.id!]),
            NodeRenameMode.prefix,
            text: 'Renamed ',
          ),
          (success: 1, failed: 0),
        );
        expect(
          (await library.listNodes()).items.single.name,
          'Renamed Desktop-Local-Fixture',
        );
        expect(await library.nodeActions.delete(NodeSelection.ids([node.id!])), (
          success: 1,
          failed: 0,
        ));
        expect((await library.getNodeFacets()).total, 0);

        final filters = library.nodeFilters;
        expect(await filters.list(), isEmpty);
        await expectLater(
          filters.save(
            name: 'Invalid fixture',
            target: SourceFilterTarget.name,
            pattern: '[',
            enabled: true,
          ),
          throwsA(isA<ApiException>()),
        );
        await filters.save(
          name: 'Fixture filter',
          target: SourceFilterTarget.name,
          pattern: '(?i)^synthetic ignored node',
          enabled: false,
        );
        final nodeFilter = (await filters.list()).single;
        await filters.save(
          id: nodeFilter.id,
          name: 'Renamed fixture filter',
          target: nodeFilter.target,
          enabled: false,
        );
        await filters.setEnabled(nodeFilter.id, true);
        final enabled = (await filters.list()).single;
        expect(enabled.name, 'Renamed fixture filter');
        expect(enabled.enabled, isTrue);
        await filters.delete(nodeFilter.id);
        expect(await filters.list(), isEmpty);

        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        try {
          upstream.listen((request) {
            request.response.write(
              'ss://$secret@127.0.0.1:61235#Desktop-Subscription-Fixture\n',
            );
            unawaited(request.response.close());
          });
          await api.saveSubscription(
            name: 'Desktop test subscription',
            url: 'http://127.0.0.1:${upstream.port}/fixture',
          );
          final deadline = Stopwatch()..start();
          while (true) {
            final subscription = (await api.listSubscriptions()).singleWhere(
              (item) => !item.isManual,
            );
            // New rows start as "updated" before the async sync has run.
            if (subscription.syncStatus == 'updated' &&
                subscription.lastSync != null) {
              expect(subscription.nodeCount, 1);
              final syncStarted = await library.saveSubscription(
                id: subscription.id,
                name: 'Renamed test subscription',
                options: const LibrarySubscriptionOptions(
                  userAgent: 'Desktop-Fixture/1.0',
                  timeoutSeconds: 45,
                ),
              );
              expect(syncStarted, isFalse);
              final saved = (await library.listSubscriptions()).singleWhere(
                (s) => !s.isManual,
              );
              expect(saved.name, 'Renamed test subscription');
              expect(saved.options.timeoutSeconds, 45);
              expect(saved.options.userAgent, 'Desktop-Fixture/1.0');
              expect(
                (await api.listSubscriptions())
                    .singleWhere((s) => !s.isManual)
                    .name,
                'Renamed test subscription',
              );
              expect((await api.importNodes(input)).subscriptionId, localId);
              await api.clearLocalSubscription(localId);
              final cleared = (await library.listSubscriptions()).singleWhere(
                (item) => item.id == localId,
              );
              expect(cleared.isManual, isTrue);
              expect(cleared.nodeCount, 0);
              expect(
                (await library.listNodes(subscriptionId: saved.id)).total,
                1,
              );
              await api.deleteSubscription(subscription.id);
              expect((await api.listSubscriptions()).single.isManual, isTrue);
              break;
            }
            if (subscription.syncStatus == 'failed' ||
                deadline.elapsed > const Duration(seconds: 10)) {
              fail('The loopback-only subscription did not finish syncing.');
            }
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        } finally {
          await upstream.close(force: true);
        }

        final routing = RoutingApi(api.workspaceRequest);
        expect(
          (await routing.listGeoAssets()).map((item) => item.type),
          containsAll(['GeoIP', 'GeoSite']),
        );
        expect(await routing.listRuleSubscriptions(), isEmpty);
        final rule = await routing.createRule(
          RouteRuleDraft(
            name: 'Desktop manual rule fixture',
            type: ManualRouteType.domain,
            values: const ['desktop-rule.invalid'],
            action: ManualRouteAction.direct,
            enabled: false,
            invert: false,
          ),
        );
        expect(
          (await routing.listRules()).any((item) => item.id == rule.id),
          isTrue,
        );
        final changedRule = await routing.setEnabled(rule, true);
        expect(changedRule.enabled, isTrue);
        await routing.deleteRule(changedRule);
        expect(
          (await routing.listRules()).any((item) => item.id == rule.id),
          isFalse,
        );

        final dns = DnsApi(api.workspaceRequest);
        const serverTag = 'desktop-loopback-dns';
        await dns.saveServer(
          tag: serverTag,
          type: 'udp',
          enabled: true,
          detour: '',
          replacementAddress: '127.0.0.1:53531',
          addressResolver: 'fixture-bootstrap',
          addressStrategy: 'ipv4_only',
          strategy: 'prefer_ipv6',
          clientSubnet: '192.0.2.0/24',
        );
        final dnsServer = (await dns.listServers()).singleWhere(
          (item) => item.tag == serverTag,
        );
        expect(dnsServer.addressLabel, '127.0.0.1:53531');
        expect(dnsServer.addressResolver, 'fixture-bootstrap');
        expect(dnsServer.addressStrategy, 'ipv4_only');
        expect(dnsServer.strategy, 'prefer_ipv6');
        expect(dnsServer.clientSubnetLabel, '192.0.2.0/24');
        await dns.saveRule(
          newPriority: 12000,
          server: dnsServer,
          matches: const {
            'domain': ['desktop-rule.invalid'],
            'query_type': ['A', '65'],
            'clash_mode': ['rule'],
          },
          enabled: false,
          disableCache: false,
          rewriteTtl: 60,
          clientSubnet: '192.0.2.0/24',
        );
        final referencingRules = (await dns.listRules()).where(
          (item) => item.server == serverTag,
        );
        final dnsRule = referencingRules.singleWhere(
          (item) => item.editableMatches?.containsKey('query_type') == true,
        );
        expect(dnsRule.editableMatches, {
          'domain': ['desktop-rule.invalid'],
          'query_type': ['A', '65'],
          'clash_mode': ['rule'],
        });
        await dns.setRuleEnabled(dnsRule, dnsServer, true);
        final updatedRules = await dns.listRules();
        final enabledRule = updatedRules.singleWhere(
          (rule) => rule.id == dnsRule.id,
        );
        expect(enabledRule.enabled, isTrue);
        expect(enabledRule.rewriteTtl, 60);
        expect(enabledRule.clientSubnetLabel, '192.0.2.0/24');
        // The first usable server also creates a local-real-IP exception.
        for (final rule in updatedRules.where((r) => r.server == serverTag)) {
          await dns.deleteRule(rule);
        }
        await dns.deleteServer(dnsServer);
        await dns.getGlobal();
        const hostDomain = 'desktop-host.invalid';
        await dns.saveHost(
          domain: hostDomain,
          addresses: const ['127.0.0.1'],
          enabled: false,
          comment: 'Desktop Hosts fixture',
        );
        final hosts = await dns.listHosts();
        final host = hosts.singleWhere((item) => item.domain == hostDomain);
        expect(host.enabled, isFalse);
        await dns.deleteHost(host);
        expect(
          (await dns.listHosts()).any((item) => item.id == host.id),
          isFalse,
        );

        // The subscription cleanup above deliberately removed every node.
        // Supply the DNS proxy dependency before validating another preview.
        expect((await api.importNodes(input)).imported, 1);
        const generated = 'desktop-generated-fixture.json';
        final preview = await api.generateConfiguration(
          mixedPort: mixedPort,
          outbound: 'direct',
        );
        expect(preview.counts[ConfigModule.inbounds], greaterThan(0));
        expect(preview.counts[ConfigModule.outbounds], greaterThan(0));
        expect(preview.counts[ConfigModule.ntp], 0);
        final experimental = preview.config['experimental'] as Map;
        final clash = experimental['clash_api'] as Map;
        expect(clash.keys, ['default_mode']);
        expect((await api.getConfig()).fileName, configName);
        await api.saveGeneratedConfig(generated);
        expect((await api.getConfig()).fileName, generated);
        expect((await api.getRuntime()).status, 'stopped');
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
