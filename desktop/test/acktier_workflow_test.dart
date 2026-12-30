import 'dart:convert';
import 'dart:io';

import 'package:acktier_app/acktier.dart' as tier;
import 'package:ackwrap_desktop/acktier_api.dart';
import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/desktop_app.dart';
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_desktop/ui/acktier/acktier_files.dart';
import 'package:ackwrap_desktop/ui/acktier/acktier_page.dart';
import 'package:ackwrap_desktop/ui/workspace_page_insets.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  test(
    'draft requests preserve uint64 source and the viewed revision',
    () async {
      final fixture = await _Fixture.open();
      final transport = fixture.connect();
      addTearDown(() async {
        transport.close();
        await fixture.close();
      });
      final api = AckTierApi(transport).policy;
      final draft = await api.create(
        name: 'Fixture draft',
        note: '',
        fromActive: false,
        source: _Fixture.policySource,
      );
      expect(draft.source, _Fixture.policySource);
      expect(draft.info.revision, _Fixture.revision);
      expect(draft.members.single.name, 'Fixture device');
      expect(
        fixture.calls.last.body,
        contains('"policy":${_Fixture.policySource}'),
      );

      final analysis = await api.validate(draft.source);
      expect(analysis.valid, isTrue);
      expect(fixture.calls.last.body, '{"policy":${_Fixture.policySource}}');

      await expectLater(
        api.update(
          draft.info,
          name: 'Edited',
          note: '',
          rebase: true,
          source: draft.source,
        ),
        throwsA(
          isA<ApiException>().having(
            (error) => error.message,
            'message',
            strings.ackTierDraftChanged,
          ),
        ),
      );
      expect(fixture.calls.last.revision, _Fixture.revision);
      expect(fixture.calls.last.body, contains('"rebase":true'));
      expect(
        fixture.calls.last.body,
        contains('"policy":${_Fixture.policySource}'),
      );
      expect(
        utf8.decode(await api.export(draft.info)),
        '${_Fixture.policySource}\n',
      );
      expect(fixture.calls.last.revision, _Fixture.revision);
      expect(fixture.unauthorized, 0);
      final count = fixture.calls.length;
      await expectLater(
        api.create(
          name: 'Invalid',
          note: '',
          fromActive: false,
          source: '{"members":[{"routes":["::/0"]}],"acl":{}}',
        ),
        throwsA(isA<ApiException>()),
      );
      expect(fixture.calls, hasLength(count));
    },
  );

  test(
    'stale reads and failed writes cannot replace the authorized path',
    () async {
      final fixture = await _Fixture.open();
      final transport = fixture.connect();
      addTearDown(() async {
        transport.close();
        await fixture.close();
      });
      final node = AckwrapNodeBackend(AckTierApi(transport));
      fixture.meshState = 'running';
      final stale = node.refresh(current: () => false);
      await stale;
      expect(node.nodeStatus, isNull);
      await node.refresh(current: () => true);
      fixture.rejectRelay = true;
      await expectLater(
        node.setPeerRelay('pk-fixture-peer', 'pk-fixture-relay'),
        throwsA(
          isA<tier.AppFailure>().having(
            (error) => error.detail,
            'safe detail',
            strings.ackTierDiagnosticFailed,
          ),
        ),
      );
      expect(node.nodeStatus!['peers'].first['peerRelay'], 'auto');
      fixture.authorized = false;
      await node.refresh(current: () => true);
      expect(node.nodeStatus, isNull);
      expect(node.meshStatus, isNull);
      final count = fixture.calls.length;
      await expectLater(node.netCheck(), throwsA(isA<tier.AppFailure>()));
      expect(fixture.calls, hasLength(count));
    },
  );

  testWidgets(
    'local mesh retries a failed start and retains connection settings',
    (tester) async {
      final fixture = (await tester.runAsync(_Fixture.open))!;
      final transport = fixture.connect();
      fixture
        ..configured = false
        ..failStart = true;
      _size(tester, const Size(1440, 850));
      try {
        await tester.pumpWidget(
          _meshWorkspace(AckTierPage(api: AckTierApi(transport))),
        );
        await _action(tester, strings.ackTierStart);
        await _wait(tester, find.byType(tier.LocalNodeEnrollmentCodeField));
        expect(find.text(strings.ackTierApprovalHint), findsOneWidget);
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method != 'Clipboard.getData') return null;
          return {
            'text': '{"acktierInvite":1,"serverUrl":"https://mesh.example.test","authKey":"fixture-key"}',
          };
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        await _tap(tester, find.byTooltip(strings.paste));
        expect(fixture.calls.any((c) => c.path.endsWith('/start')), isFalse);
        expect(
          _field(tester, strings.ackTierServerUrl).controller?.text,
          'https://mesh.example.test',
        );
        await _enter(
          tester,
          strings.ackTierTrustFile,
          r'C:\fixture\trust.json',
        );
        await _action(tester, strings.ackTierStart, inDialog: true);
        await _wait(tester, find.text(strings.ackTierStartFailed));
        expect(find.text(_Fixture.privateError), findsNothing);
        await _action(tester, strings.ackTierStart, inDialog: true);
        await _wait(tester, find.text(strings.ackTierStandalone));
        expect(
          jsonDecode(
            fixture.calls
                .lastWhere((call) => call.path.endsWith('/start'))
                .body,
          ),
          {
            'server_url': 'https://mesh.example.test',
            'auth_key': 'fixture-key',
            'owner_trust_file': r'C:\fixture\trust.json',
          },
        );
        await _action(tester, strings.ackTierStop);
        await _wait(
          tester,
          find.widgetWithText(AckwrapActionButton, strings.ackTierStart),
        );
        expect(fixture.meshState, 'stopped');
        await _tab(tester, strings.ackTierConfigTab);
        await _cockpitInput(
          tester,
          strings.ackTierServerUrl,
          'https://mesh.example.test',
        );
        await _action(tester, strings.ackTierJoin);
        expect(
          _field(tester, strings.ackTierServerUrl).controller?.text,
          'https://mesh.example.test',
        );
        expect(
          _field(tester, strings.ackTierTrustFile).controller?.text,
          r'C:\fixture\trust.json',
        );
        expect(
          tester
              .widget<tier.CockpitField>(
                find.descendant(
                  of: find.byType(tier.LocalNodeEnrollmentCodeField),
                  matching: find.byType(tier.CockpitField),
                ),
              )
              .controller
              ?.text,
          isEmpty,
        );
        await _action(tester, strings.cancel, inDialog: true);
        expect(fixture.unauthorized, 0);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        transport.close();
        await tester.runAsync(fixture.close);
      }
    },
  );

  testWidgets(
    'the P2P card enrolls without a center and follows approval and resume',
    (tester) async {
      _language(const Locale('en'));
      _size(tester, const Size(450, 800));
      final fixture = (await tester.runAsync(_Fixture.open))!;
      final transport = fixture.connect();
      try {
        await tester.pumpWidget(
          _meshWorkspace(AckTierPage(api: AckTierApi(transport))),
        );
        await _tab(tester, strings.ackTierConfigTab);
        final card = find.byType(tier.DecentralizedMeshCard);
        await _wait(tester, card);
        expect(
          tester.getTopLeft(card).dy,
          greaterThanOrEqualTo(
            tester.getBottomLeft(find.byType(tier.TransportListenersPanel)).dy,
          ),
        );
        await _tap(tester, find.text('Join via invite'));
        await _cockpitInput(tester, 'Invite URI', 'acktier-p2p://v1/synthetic');
        await _tap(tester, find.text('Join'));
        await _wait(tester, find.text(strings.ackTierP2PWaiting));
        expect(find.text(strings.ackTierAwaitingOwner), findsNothing);
        expect(find.text('fixture-network'), findsOneWidget);
        expect(
          fixture.calls.where((c) => c.path.endsWith('/overview')),
          isEmpty,
        );
        expect(fixture.calls.where((c) => c.path.endsWith('/start')), isEmpty);
        final join = fixture.calls.singleWhere(
          (c) => c.path.endsWith('/p2p/join'),
        );
        expect(jsonDecode(join.body), containsPair('hostname', 'desktop-node'));
        expect(jsonDecode(join.body), containsPair('replaceExisting', false));
        fixture.meshState = 'running';
        await tester.pump(const Duration(seconds: 5));
        await _wait(tester, find.byType(tier.DevicePublicKeyBanner));
        expect(find.text(strings.ackTierP2PWaiting), findsNothing);
        await _action(tester, strings.ackTierStop);
        await _wait(tester, find.text(strings.ackTierP2PSaved));
        expect(find.text('fixture-network'), findsNothing);
        await _tap(tester, find.text(strings.ackTierP2PResume).first);
        await _wait(tester, find.text('fixture-network'));
        expect(
          fixture.calls.any((c) => c.path.endsWith('/p2p/resume')),
          isTrue,
        );
        expect(fixture.unauthorized, 0);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        transport.close();
        await tester.runAsync(fixture.close);
      }
    },
  );

  testWidgets(
    'P2P admin identity is protected when replacing or changing connection',
    (tester) async {
      _language(const Locale('en'));
      _size(tester, const Size(1220, 880));
      final fixture = (await tester.runAsync(_Fixture.open))!;
      final transport = fixture.connect();
      try {
        await tester.pumpWidget(
          _meshWorkspace(AckTierPage(api: AckTierApi(transport))),
        );
        await _tab(tester, strings.ackTierConfigTab);
        await _tap(tester, find.text('Create network'));
        await _tap(tester, find.text('Create'));
        await _wait(tester, find.text('Export recovery'));
        await _action(tester, strings.ackTierStop);
        await _wait(tester, find.text(strings.ackTierP2PSaved));
        await _tap(tester, find.text('Create network'));
        await _tap(tester, find.text('Create'));
        await _action(tester, strings.cancel, inDialog: true);
        await _wait(tester, find.text(strings.ackTierP2PKept));
        expect(
          fixture.calls.where((c) => c.path.endsWith('/p2p/init')),
          hasLength(1),
        );
        await _tap(tester, find.text(strings.ackTierP2PResume).first);
        await _tap(tester, find.text('Export recovery'));
        await _wait(tester, find.text('Recovery passphrase'));
        await tester.pumpWidget(
          _meshWorkspace(AckTierPage(api: AckTierApi(transport))),
        );
        await tester.pumpAndSettle();
        expect(find.text('Recovery passphrase'), findsNothing);
        expect(
          fixture.calls.any((c) => c.path.endsWith('/recovery/export')),
          isFalse,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        transport.close();
        await tester.runAsync(fixture.close);
      }
    },
  );

  for (final width in [430.0, 1440.0]) {
    testWidgets(
      'failed status read hides stale mesh controls until recovery at $width',
      (tester) async {
        final fixture = (await tester.runAsync(_Fixture.open))!;
        final transport = fixture.connect();
        _size(tester, Size(width, 850));
        try {
          await tester.pumpWidget(
            _meshWorkspace(AckTierPage(api: AckTierApi(transport))),
          );
          await _wait(tester, find.text(strings.ackTierStart));
          fixture.failStatus = true;
          await _action(tester, strings.refresh);
          await _wait(tester, find.text(strings.unknown));
          expect(find.text(strings.ackTierStart), findsNothing);
          expect(find.text(strings.ackTierStop), findsNothing);
          fixture.failStatus = false;
          await _action(tester, strings.refresh);
          await _wait(tester, find.text(strings.ackTierStart));
          expect(fixture.calls.any((c) => c.path.endsWith('/start')), isFalse);
          await _tab(tester, strings.ackTierConfigTab);
          await _action(tester, strings.ackTierDeleteEnrollment);
          fixture.failStatus = true;
          await tester.pump(const Duration(seconds: 4));
          await _wait(tester, find.text(strings.unknown));
          await _action(tester, strings.delete, inDialog: true);
          await _wait(
            tester,
            find.text(strings.connectionOrConfigurationStatusHasChanged),
          );
          expect(fixture.enrollmentDeleted, isFalse);
          await _action(tester, strings.cancel, inDialog: true);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          transport.close();
          await tester.runAsync(fixture.close);
        }
      },
    );
  }

  testWidgets('keyless join closes the form and shows pending approval', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(_Fixture.open))!;
    final transport = fixture.connect();
    fixture
      ..configured = false
      ..awaitingApproval = true;
    _size(tester, const Size(1440, 850));
    try {
      await tester.pumpWidget(
        _meshWorkspace(AckTierPage(api: AckTierApi(transport))),
      );
      await _action(tester, strings.ackTierStart);
      await _enter(
        tester,
        strings.ackTierServerUrl,
        'https://mesh.example.test',
      );
      await _enter(tester, strings.ackTierTrustFile, 'fixture/trust.json');
      await _tap(tester, find.text(strings.ackTierTrustContent));
      const input = ValueKey('acktier-trust-json-input');
      final trust = '{"publicKey":"${'b' * 64}","minimumVersion":1}';
      await tester.enterText(
        find.byKey(input),
        '{"seed":"not-public",${trust.substring(1)}',
      );
      await _action(tester, strings.ackTierSubmitJoinRequest, inDialog: true);
      await _wait(tester, find.text(strings.ackTierInvalidTrust));
      expect(fixture.calls.any((c) => c.path.endsWith('/start')), isFalse);
      await tester.enterText(find.byKey(input), trust);
      await _action(tester, strings.ackTierSubmitJoinRequest, inDialog: true);
      await _wait(tester, find.text(strings.ackTierAwaitingApproval));
      expect(find.text(strings.ackTierSubmitJoinRequest), findsNothing);
      expect(
        jsonDecode(
          fixture.calls.lastWhere((call) => call.path.endsWith('/start')).body,
        ),
        {'server_url': 'https://mesh.example.test', 'enrollment_trust': trust},
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      transport.close();
      await tester.runAsync(fixture.close);
    }
  });

  testWidgets(
    'join routes require opt-in and signed files require confirmation',
    (tester) async {
      final fixture = (await tester.runAsync(_Fixture.open))!;
      final transport = fixture.connect();
      final files = _TestFiles();
      _size(tester, const Size(430, 760));
      try {
        await tester.pumpWidget(
          _meshWorkspace(AckTierPage(api: AckTierApi(transport), files: files)),
        );
        await _tab(tester, strings.ackTierPolicy);
        await _policyTab(tester, strings.ackTierMembersTab);
        await _refreshCenterList(tester);
        expect(_selectedTab(tester), strings.ackTierPolicy);
        await _action(tester, strings.ackTierUseRequest);
        final route = find.widgetWithText(CheckboxListTile, '192.0.2.0/24');
        expect(tester.widget<CheckboxListTile>(route).value, isFalse);
        expect(find.textContaining('::/0'), findsNothing);
        await _enter(tester, strings.ackTierAdditionalRoutes, '0.0.0.0/0');
        await _action(tester, strings.add, inDialog: true);
        await _wait(tester, find.text(strings.ackTierSubnetOnly));
        expect(fixture.calls.any((c) => c.path.endsWith('/members')), isFalse);
        await _enter(tester, strings.ackTierAdditionalRoutes, '');
        await _tap(tester, route);
        await _action(tester, strings.add, inDialog: true);
        await _wait(tester, find.text(strings.ackTierMemberAdded));
        final member = fixture.calls.lastWhere(
          (call) => call.path.endsWith('/members'),
        );
        expect(member.revision, _Fixture.revision);
        expect(
          jsonDecode(member.body),
          containsPair('routes', ['192.0.2.0/24']),
        );

        await _policyTab(tester, strings.ackTierKeys);
        await _refreshCenterList(tester);
        await _action(tester, strings.ackTierCreateKey);
        await _enter(tester, strings.name, 'Fixture join key');
        await _action(tester, strings.ackTierCreateKey, inDialog: true);
        await _wait(tester, find.text(strings.ackTierKeyCreated));
        expect(find.text(_Fixture.joinKey), findsNothing);
        await _action(tester, strings.ackTierShowKey);
        await _wait(tester, find.text(_Fixture.joinKey));
        await _action(tester, strings.ackTierHideKey);
        expect(find.text(_Fixture.joinKey), findsNothing);
        await _action(tester, strings.ackTierRevokeKey);
        await _action(tester, strings.ackTierRevokeKey, inDialog: true);
        await _wait(tester, find.text(strings.ackTierKeyRevoked));
        expect(find.text(strings.ackTierKeyCreated), findsNothing);

        await _action(tester, strings.ackTierOpenPublication);
        expect(_selectedTab(tester), strings.ackTierPolicy);
        await _action(tester, strings.ackTierSelectAuthorization);
        await _wait(tester, find.text(strings.ackTierInvalidAuthorization));
        expect(fixture.signedCalls, isEmpty);

        files.authorization = _Fixture.signedSource;
        await _action(tester, strings.ackTierSelectAuthorization);
        await _wait(tester, find.text(strings.ackTierConfirmPublication));
        expect(fixture.signedCalls.length, 1);
        await _action(tester, strings.cancel, inDialog: true);
        expect(fixture.published, isFalse);

        await _action(tester, strings.ackTierSelectAuthorization);
        await _action(tester, strings.ackTierPublish, inDialog: true);
        await _wait(
          tester,
          find.text(strings.ackTierPublished(_Fixture.version)),
        );
        await _action(tester, strings.details);
        await _wait(
          tester,
          find.text(
            '${strings.ackTierPublicationDetails} · v${_Fixture.version}',
          ),
        );
        expect(fixture.published, isTrue);
        expect(
          fixture.signedCalls.map((call) => call.body),
          everyElement(_Fixture.signedSource),
        );
        expect(fixture.signedCalls.length, 3);
        expect(fixture.unauthorized, 0);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        transport.close();
        await tester.runAsync(fixture.close);
      }
    },
  );

  testWidgets(
    'ordinary member hides ACL tab and jump controls until center delegation is available',
    (tester) async {
      _language(const Locale('zh'));
      _size(tester, const Size(430, 760));
      final fixture = (await tester.runAsync(_Fixture.open))!
        ..configured = false
        ..meshState = 'running';
      final transport = fixture.connect();
      try {
        await tester.pumpWidget(
          _meshWorkspace(AckTierPage(api: AckTierApi(transport))),
        );
        await _wait(tester, find.byType(tier.LocalNodeOverview));
        expect(find.byKey(const ValueKey('acktier-tab-policy')), findsNothing);
        expect(
          tester
              .widget<tier.LocalNodeOverview>(
                find.byType(tier.LocalNodeOverview),
              )
              .onOpenPolicy,
          isNull,
        );
        await _tab(tester, strings.ackTierPeersTab);
        await _wait(tester, find.byType(tier.LocalNodePeersTab));
        expect(
          tester
              .widget<tier.LocalNodePeersTab>(
                find.byType(tier.LocalNodePeersTab),
              )
              .onManageNetwork,
          isNull,
        );
        expect(find.text('本地网络所有者'), findsNothing);
        expect(find.text('Local network owner'), findsNothing);
        expect(fixture.calls.any((c) => c.path.contains('/policy/')), isFalse);

        fixture.configured = true;
        await _action(tester, strings.refresh);
        await _wait(tester, find.byKey(const ValueKey('acktier-tab-policy')));
        await _tab(tester, strings.ackTierPolicy);
        await _wait(
          tester,
          find.byKey(const ValueKey('acktier-policy-metrics')),
        );
        await _policyTab(tester, strings.ackTierMembersTab);
        await _wait(tester, find.text('Fixture center device'));
        expect(
          fixture.calls.where((c) => c.path.endsWith('/center')),
          hasLength(2),
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        transport.close();
        await tester.runAsync(fixture.close);
      }
    },
  );

  testWidgets(
    'without a draft, ACL shows read-only compiled rules or the matching source',
    (tester) async {
      _size(tester, const Size(940, 760));
      final fixture = (await tester.runAsync(_Fixture.open))!
        ..hasDraft = false
        ..published = true;
      final transport = fixture.connect();
      try {
        await tester.pumpWidget(
          _meshWorkspace(AckTierPage(api: AckTierApi(transport))),
        );
        await _tab(tester, strings.ackTierPolicy);
        final table = find.byKey(const ValueKey('acktier-rule-table'));
        await _wait(tester, table);
        expect(find.text('${strings.port}: 8443'), findsOneWidget);
        expect(find.text('${strings.ackTierAny} IPv4'), findsOneWidget);
        expect(find.text(strings.ackTierActive), findsOneWidget);
        expect(find.byType(tier.StudioAclTab), findsNothing);
        expect(find.text(strings.edit), findsNothing);
        _expectNoExit();
        fixture.sourceAvailable = true;
        await _action(tester, strings.refresh);
        await _wait(tester, find.text('nas:443'));
        expect(find.text('${strings.port}: 8443'), findsNothing);
        expect(find.byType(tier.StudioAclTab), findsNothing);
        expect(fixture.calls.where((c) => c.path.endsWith('/acl')), isEmpty);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        transport.close();
        await tester.runAsync(fixture.close);
      }
    },
  );

  testWidgets(
    'wide ACL keeps original rule positions and saves only the selected draft ACL',
    (tester) async {
      _language(const Locale('zh'));
      _size(tester, const Size(1920, 960));
      final fixture = (await tester.runAsync(_Fixture.open))!
        ..meshState = 'running';
      final transport = fixture.connect();
      try {
        await tester.pumpWidget(
          _meshWorkspace(AckTierPage(api: AckTierApi(transport))),
        );
        await _wait(tester, find.byType(tier.LocalNodeOverview));
        final toolbar = tester.getRect(
          find.byKey(const ValueKey('acktier-toolbar')),
        );
        expect(toolbar.width, greaterThan(1800));
        await _tab(tester, strings.ackTierPolicy);
        final table = find.byKey(const ValueKey('acktier-rule-table'));
        await _wait(tester, table);
        final metrics = tester.getRect(
          find.byKey(const ValueKey('acktier-policy-metrics')),
        );
        expect(metrics.left, toolbar.left);
        expect(metrics.right, toolbar.right);
        expect(tester.getSize(table).width, greaterThan(1800));
        expect(find.byType(tier.PolicyTopKpisBar), findsOneWidget);
        expect(find.text('12,345'), findsOneWidget);
        expect(find.text('拦截 17'), findsOneWidget);
        expect(find.text(strings.ackTierUnsigned), findsOneWidget);
        expect(find.text('命中数'), findsOneWidget);
        expect(find.text('测试连通性'), findsOneWidget);
        expect(find.text('快捷场景向导'), findsOneWidget);
        _expectNoExit();
        final search = find.descendant(
          of: find.byType(tier.CockpitSearchField),
          matching: find.byType(EditableText),
        );
        await tester.enterText(search, '5353');
        await tester.pump();
        expect(find.text('#2'), findsOneWidget);
        expect(find.text('#1'), findsNothing);
        final move = tester.widgetList<IconButton>(
          find.byWidgetPredicate(
            (w) => w is IconButton && w.tooltip == '清空搜索后可调整顺序',
          ),
        );
        expect(move, hasLength(2));
        expect(move.every((w) => w.onPressed == null), isTrue);
        await _tap(tester, find.byTooltip('编辑 ACL 规则'));
        _expectNoExit();
        await _tap(tester, find.text('运维 SSH/HTTPS'));
        await _tap(tester, find.byType(FilledButton).last);
        await tester.enterText(search, '');
        await tester.pump();
        expect(fixture.savedAcl, isNull);
        fixture.aclConflict = true;
        await _action(tester, strings.ackTierSaveAcl);
        await _wait(tester, find.text(strings.ackTierDraftChanged));
        expect(find.textContaining('22,443'), findsWidgets);
        fixture.aclConflict = false;
        await _action(tester, strings.ackTierSaveAcl);
        await _wait(tester, find.text(strings.ackTierAclSaved));
        final saved = fixture.calls.lastWhere((c) => c.path.endsWith('/acl'));
        expect(saved.revision, _Fixture.revision);
        final acl = jsonDecode(saved.body) as Map<String, dynamic>;
        expect(acl.keys, unorderedEquals(['acls', 'hosts', 'groups']));
        expect(acl['acls'][0]['dst'], ['nas:443']);
        expect(acl['acls'][1]['dst'], ['*:22,443']);
        expect(acl['hosts']['dns'], '192.0.2.53');
        await _tap(tester, find.byTooltip('复制规则').first);
        await _wait(tester, find.text('${strings.ackTierAclRules} (4)'));
        expect(fixture.savedAcl, saved.body);
        await _action(tester, strings.ackTierSaveAcl);
        await _wait(
          tester,
          find.byWidgetPredicate(
            (w) =>
                w is AckwrapActionButton &&
                w.label == strings.ackTierExportPolicy &&
                w.onPressed != null,
          ),
        );
        expect(
          fixture.calls.lastWhere((c) => c.path.endsWith('/acl')).revision,
          _Fixture.updatedRevision,
        );
        expect(jsonDecode(fixture.savedAcl!)['acls'], hasLength(4));
        await _policyTab(tester, strings.ackTierSourceTab);
        expect(find.textContaining(_Fixture.version), findsOneWidget);
        tester.view.physicalSize = const Size(430, 760);
        await tester.pump();
        await _policyTab(tester, strings.ackTierAclRules);
        await _wait(tester, find.textContaining('22,443'));
        await _tap(tester, find.text('快捷场景向导'));
        await _wait(tester, find.text('全网互联放行'));
        _expectNoExit();
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        transport.close();
        await tester.runAsync(fixture.close);
      }
    },
  );

  testWidgets(
    'mixed ACL edits retain hidden selectors and discard reloads the draft',
    (tester) async {
      _language(const Locale('en'));
      _size(tester, const Size(1200, 850));
      final fixture = (await tester.runAsync(_Fixture.open))!
        ..savedAcl =
            '{"hosts":{"external":"0.0.0.0/0"},"acls":['
            '{"action":"accept","src":["*"],"dst":["external:443"]},'
            '{"action":"drop","src":["*"],"dst":["nas:53","autogroup:internet:443","[::/0]:443"]}]}';
      final transport = fixture.connect();
      try {
        await tester.pumpWidget(
          _meshWorkspace(AckTierPage(api: AckTierApi(transport))),
        );
        await _tab(tester, strings.ackTierPolicy);
        await _wait(tester, find.text('#2'));
        expect(find.text('#1'), findsNothing);
        expect(find.text('${strings.ackTierAclRules} (1)'), findsOneWidget);
        _expectNoExit();
        await _tap(
          tester,
          find
              .descendant(
                of: find.byType(tier.StudioAclTab),
                matching: find.byIcon(Icons.copy_rounded),
              )
              .first,
        );
        await _action(tester, strings.ackTierDiscardAcl);
        await _wait(
          tester,
          find.byWidgetPredicate(
            (w) =>
                w is AckwrapActionButton &&
                w.label == strings.ackTierExportPolicy &&
                w.onPressed != null,
          ),
        );
        expect(find.text('${strings.ackTierAclRules} (1)'), findsOneWidget);
        expect(fixture.calls.where((c) => c.path.endsWith('/acl')), isEmpty);
        await _tap(tester, find.byTooltip('Delete'));
        await _action(tester, strings.ackTierSaveAcl);
        await _wait(tester, find.text(strings.ackTierAclSaved));
        final rules = jsonDecode(fixture.savedAcl!)['acls'];
        expect(rules[0]['dst'], ['external:443']);
        expect(rules[1]['dst'], ['autogroup:internet:443', '[::/0]:443']);
        expect(rules[1]['action'], 'drop');
        await _policyTab(tester, strings.ackTierSourceTab);
        await _wait(tester, find.text(strings.ackTierRedactedPolicy));
        _expectNoExit();
        expect(fixture.signedCalls, isEmpty);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        transport.close();
        await tester.runAsync(fixture.close);
      }
    },
  );

  testWidgets(
    'advanced tools opens the connected mesh workbench from the sidebar',
    (tester) async {
      _language(const Locale('zh'));
      _size(tester, const Size(1160, 760));
      final fixture = (await tester.runAsync(_Fixture.open))!
        ..meshState = 'running';
      try {
        await tester.pumpWidget(
          AckwrapDesktopApp(
            initialEndpoint: fixture.endpoint.toString(),
            initialToken: _Fixture.token,
            probe: (_) async =>
                (address: null, milliseconds: null, details: null),
          ),
        );
        await _tap(tester, find.byKey(const ValueKey('desktop-nav-advanced')));
        final entry = find.byKey(const ValueKey('desktop-nav-ackTier'));
        await _tap(tester, entry);
        await _wait(tester, find.byType(tier.LocalNodeOverview));
        final item = tester.widget<AckwrapNavigationItem>(entry);
        expect(item.label, '异地组网');
        expect(item.selected, isTrue);
        final labels = tester.widgetList<AckwrapChoice>(_meshTabs);
        expect(labels.map((tab) => tab.label), [
          '概览',
          '节点',
          '策略与 ACL',
          '诊断',
          '配置',
          '日志',
        ]);
        expect(_selectedTab(tester), '概览');
        expect(find.byType(tier.TopologyPreview), findsOneWidget);
        await _tab(tester, strings.ackTierPeersTab);
        await _wait(tester, find.byType(tier.LocalNodePeersTab));
        expect(find.text('fixture-peer'), findsWidgets);
        _expectNoExit();
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(fixture.close);
      }
    },
  );

  testWidgets(
    'local workbench edits peer paths, configures networking, and deletes enrollment',
    (tester) async {
      _language(const Locale('en'));
      final fixture = (await tester.runAsync(_Fixture.open))!;
      final transport = fixture.connect();
      fixture
        ..configured = false
        ..meshState = 'running'
        ..lastPeerTransport = 'auto';
      _size(tester, const Size(1440, 900));
      try {
        await tester.pumpWidget(
          _meshWorkspace(AckTierPage(api: AckTierApi(transport))),
        );
        await _tab(tester, strings.ackTierPeersTab);
        await _wait(tester, find.byType(tier.LocalNodePeersTab));
        final page = tester.widget<tier.LocalNodePeersTab>(
          find.byType(tier.LocalNodePeersTab),
        );
        expect(
          page.capabilities,
          isNot(contains(tier.NodeCapability.exitNode)),
        );
        expect(
          page.capabilities,
          isNot(contains(tier.NodeCapability.icmpSimulation)),
        );
        expect(find.byKey(const ValueKey('icmp-simulation')), findsNothing);
        expect(page.onSetExitNode, isNull);
        expect(page.status!['selfName'], 'host-alias');
        expect(page.showExitInfo, isFalse);
        expect(page.status!.containsKey('serverUrl'), isFalse);
        // Exercise the toolkit with real-shaped exit fields in the snapshot.
        expect(page.status!['peers'].first['approvedRoutes'], [
          '::/0',
          '192.0.2.0/24',
        ]);
        expect(page.mesh!['routes'].first['targetName'], 'fixture-peer');
        expect(
          fixture.calls.where((c) => c.path.endsWith('/overview')),
          hasLength(1),
        );
        expect(find.text('Can relay'), findsWidgets);
        expect(find.text('Subnet'), findsWidgets);
        _expectNoExit();

        final row = find.byKey(const ValueKey('pk-fixture-peer'));
        await _tap(
          tester,
          find.descendant(of: row, matching: find.text('Path settings')),
        );
        final relay = find.byKey(const ValueKey('peer-relay-pk-fixture-peer'));
        await _tap(
          tester,
          find.descendant(of: relay, matching: find.text('fixture-relay')),
        );
        await _wait(tester, find.text('Relay selection saved'));
        expect(fixture.lastPeerRelay, 'pk-fixture-relay');
        await _wait(tester, find.text('fixture-relay → fixture-peer'));
        await _tap(
          tester,
          find.descendant(
            of: find.byKey(const ValueKey('peer-hop-proto-1')),
            matching: find.text('Hysteria2'),
          ),
        );
        await _wait(tester, find.text('Relay selection saved'));
        await _tap(tester, find.byKey(const ValueKey('peer-hop-slot-1')));
        await _tap(tester, find.text('fixture-hop').last);
        await _wait(
          tester,
          find.byWidgetPredicate(
            (widget) =>
                widget is tier.LocalNodePeersTab &&
                widget.status?['peers'].first['peerRelayHops']?.length == 3,
          ),
        );
        await _wait(tester, find.text('fixture-hop → fixture-peer'));
        expect(fixture.hops, [
          {'peer': 'pk-fixture-relay', 'protocol': 'auto'},
          {'peer': 'pk-fixture-hop', 'protocol': 'auto'},
          {'peer': 'pk-fixture-peer', 'protocol': 'hy2'},
        ]);
        _expectNoExit();
        await _tap(
          tester,
          find.descendant(of: relay, matching: find.text('Automatic')),
        );
        await _wait(tester, find.text('Relay selection saved'));
        expect(fixture.lastPeerRelay, 'auto');
        expect(fixture.hops, isEmpty);
        Navigator.of(tester.element(relay)).pop();
        await tester.pumpAndSettle();

        final protoDropdown = find.descendant(
          of: row,
          matching: find.byKey(const ValueKey('peer-transport')),
        );
        await _tap(tester, protoDropdown);
        await _tap(tester, find.text('Hysteria2').last);
        await _wait(
          tester,
          find.descendant(of: protoDropdown, matching: find.text('Hysteria2')),
        );
        expect(fixture.lastPeerTransport, 'hy2');

        await _tab(tester, strings.ackTierOverviewTab);
        await _wait(tester, find.byType(tier.LocalNodeOverview));
        expect(find.text('Recent events'), findsNothing);
        expect(find.text('No recent activity'), findsNothing);
        final overview = tester.widget<tier.LocalNodeOverview>(
          find.byType(tier.LocalNodeOverview),
        );
        expect(overview.showExitControls, isFalse);
        expect(overview.showExitInfo, isFalse);
        expect(overview.exitBackend, isNull);
        expect(find.byType(tier.TopologyPreview), findsOneWidget);
        _expectNoExit();
        await _tab(tester, strings.ackTierDiagnosticsTab);
        await _tap(tester, find.text('Ping'));
        await _wait(tester, find.textContaining('12.0 ms via udp'));
        await _cockpitInput(tester, 'Hostname', 'peer.mesh');
        await _tap(tester, find.text('Lookup'));
        await _wait(tester, find.text('10.77.0.2'));
        await _wait(
          tester,
          find.byWidgetPredicate(
            (w) =>
                w is tier.CockpitActionButton &&
                w.label == 'Run NetCheck' &&
                w.onPressed != null,
          ),
        );
        await _tap(tester, find.text('Run NetCheck'));
        await _wait(tester, find.text('17'));
        await _tap(tester, find.text('Roam refresh'));

        await _tab(tester, strings.ackTierConfigTab);
        await _wait(tester, find.byType(tier.DevicePublicKeyBanner));
        expect(
          tester
              .widget<tier.DevicePublicKeyBanner>(
                find.byType(tier.DevicePublicKeyBanner),
              )
              .nodeKey,
          'ab' * 32,
        );
        expect(find.text('TUN & routing'), findsOneWidget);
        expect(find.text('Control plane & identity'), findsOneWidget);
        expect(find.text(strings.ackTierJoin), findsNothing);
        expect(find.text(strings.ackTierManagedTun), findsOneWidget);
        await _cockpitInput(
          tester,
          strings.ackTierServerUrl,
          'https://mesh.example.test',
        );
        await _tap(tester, find.widgetWithText(ListTile, 'HY2'));
        await _tap(tester, find.text('Save transport protocols'));
        await _wait(tester, find.text('Saved for the next node start.'));
        expect(fixture.savedServerUrl, isEmpty);
        expect(fixture.savedListeners['hy2'], '0.0.0.0:0');
        _expectNoExit();
        await _action(tester, strings.ackTierSaveConfig);
        await _wait(tester, find.text(strings.ackTierConfigSaved));
        expect(fixture.savedServerUrl, 'https://mesh.example.test');

        await _action(tester, strings.ackTierImportTrust);
        final trustInput = find.byKey(
          const ValueKey('acktier-trust-json-input'),
        );
        await _wait(tester, trustInput);
        await tester.enterText(
          trustInput,
          '{"publicKey":"${'a' * 64}","minimumVersion":1}',
        );
        await tester.pump();
        await _action(tester, strings.save, inDialog: true);
        await _wait(tester, find.text(strings.ackTierTrustSaved));
        expect(fixture.trustSaved, isTrue);

        await _action(tester, strings.ackTierDeleteEnrollment);
        await _action(tester, strings.delete, inDialog: true);
        await _wait(tester, find.text(strings.ackTierEnrollmentDeleted));
        expect(fixture.enrollmentDeleted, isTrue);
        expect(
          fixture.calls.any((c) => c.path.endsWith('/network-change')),
          isTrue,
        );
        expect(fixture.calls.any((c) => c.path.contains('exit')), isFalse);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        transport.close();
        await tester.runAsync(fixture.close);
      }
    },
  );

  testWidgets(
    'replacing the backend closes the old peer dialog and drops its client',
    (tester) async {
      _language(const Locale('en'));
      _size(tester, const Size(1440, 900));
      final first = (await tester.runAsync(_Fixture.open))!
        ..meshState = 'running';
      final second = (await tester.runAsync(_Fixture.open))!;
      final oldTransport = first.connect();
      final newTransport = second.connect();
      try {
        await tester.pumpWidget(
          _meshWorkspace(AckTierPage(api: AckTierApi(oldTransport))),
        );
        await _tab(tester, strings.ackTierPeersTab);
        final peers = find.byType(tier.LocalNodePeersTab);
        await _wait(tester, peers);
        final oldClient = tester.widget<tier.LocalNodePeersTab>(peers).client;
        await _tap(
          tester,
          find.descendant(
            of: find.byKey(const ValueKey('pk-fixture-peer')),
            matching: find.text('Path settings'),
          ),
        );
        final dialog = find.byKey(const ValueKey('peer-relay-pk-fixture-peer'));
        await _wait(tester, dialog);
        await tester.pumpWidget(
          _meshWorkspace(AckTierPage(api: AckTierApi(newTransport))),
        );
        await _wait(tester, find.text(strings.ackTierStart));
        expect(dialog, findsNothing);
        expect(find.textContaining('fixture-peer'), findsNothing);
        final oldCount = first.calls.length;
        await expectLater(
          oldClient.setPeerRelay('pk-fixture-peer', 'auto'),
          throwsA(isA<tier.AppFailure>()),
        );
        await tester.pump(const Duration(seconds: 5));
        expect(first.calls, hasLength(oldCount));
        expect(
          second.calls.any((c) => c.path.endsWith('/peer-relay')),
          isFalse,
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        oldTransport.close();
        newTransport.close();
        await tester.runAsync(first.close);
        await tester.runAsync(second.close);
      }
    },
  );

  testWidgets('embedded mesh surfaces follow glass and restore defaults', (
    tester,
  ) async {
    _language(const Locale('zh'));
    final fixture = (await tester.runAsync(_Fixture.open))!
      ..meshState = 'running';
    final transport = fixture.connect();
    final api = AckTierApi(transport);
    _size(tester, const Size(380, 844));
    try {
      final page = AckTierPage(api: api);
      await tester.pumpWidget(_meshWorkspace(page, glass: true));
      await _wait(tester, find.byType(tier.LocalNodeOverview));
      await _tab(tester, strings.ackTierLogsTab);
      final logs = find.byType(tier.LocalNodeLogsTab);
      await _wait(tester, logs);
      final summary = find.byKey(const ValueKey('compact-log-summary'));
      expect(tester.getSize(summary).height, lessThan(56));
      expect(
        find.descendant(of: logs, matching: find.byType(AckwrapCard)),
        findsWidgets,
      );
      final palette = tier.CockpitPalette.of(tester.element(logs));
      expect(palette.logBackground.a, lessThan(1));
      expect(palette.logMessage, AckwrapTokens.of(tester.element(logs)).text);
      await _tab(tester, strings.ackTierConfigTab);
      await _wait(tester, find.byType(tier.CockpitField));
      final field = find.byType(tier.CockpitField).first;
      Color fill() =>
          Theme.of(tester.element(field))
              .inputDecorationTheme
              .fillColor!;
      expect(fill().a, lessThan(1));
      await tester.pumpWidget(_meshWorkspace(page));
      await tester.pump(const Duration(milliseconds: 400));
      expect(fill(), tier.CockpitPalette.light.buttonFill);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      transport.close();
      await tester.runAsync(fixture.close);
    }
  });

  testWidgets(
    'visibility, authorization and log refresh stay scoped to the session',
    (tester) async {
      _language(const Locale('zh'));
      final fixture = (await tester.runAsync(_Fixture.open))!
        ..meshState = 'running';
      final transport = fixture.connect();
      final api = AckTierApi(transport);
      _size(tester, const Size(430, 760));
      Future<void> show(bool visible) => tester.pumpWidget(
        _meshWorkspace(AckTierPage(api: api, visible: visible), dark: true),
      );
      int logRequests() =>
          fixture.calls.where((c) => c.path.endsWith('/logs')).length;
      try {
        await show(true);
        await _wait(tester, find.byType(tier.LocalNodeOverview));
        expect(find.text('最近事件'), findsNothing);
        expect(logRequests(), 0);
        await _tab(tester, strings.ackTierPeersTab);
        await _wait(tester, find.byType(tier.LocalNodePeersTab));
        _expectNoExit();
        final client = tester
            .widget<tier.LocalNodePeersTab>(find.byType(tier.LocalNodePeersTab))
            .client;
        await show(false);
        final before = fixture.calls.length;
        await tester.pump(const Duration(seconds: 9));
        expect(fixture.calls, hasLength(before));
        expect(find.byType(tier.LocalNodePeersTab), findsNothing);
        fixture.authorized = false;
        await show(true);
        await _wait(tester, find.text(strings.ackTierNotAuthorized));
        await expectLater(
          client.ping('fixture-peer'),
          throwsA(isA<tier.AppFailure>()),
        );
        expect(logRequests(), 0);
        fixture.authorized = true;
        await _action(tester, strings.refresh);
        await _wait(tester, find.byType(tier.LocalNodePeersTab));
        await _tab(tester, strings.ackTierOverviewTab);
        await _wait(tester, find.byType(tier.LocalNodeOverview));
        _expectNoExit();
        expect(logRequests(), 0);
        await _tab(tester, strings.ackTierLogsTab);
        await _wait(tester, find.text('fixture acktier log line'));
        await _tap(tester, find.text('暂停'));
        final beforePause = logRequests();
        fixture.logs += '\n2026-01-02T10:04:00Z [INFO] while paused';
        await tester.pump(const Duration(seconds: 5));
        await _wait(tester, find.text('继续'));
        expect(logRequests(), beforePause);
        expect(find.text('while paused'), findsNothing);
        await _tap(tester, find.text('继续'));
        await _wait(tester, find.text('while paused'));
        await _tap(tester, find.text('清空'));
        fixture.logs += '\n2026-01-02T10:05:00Z [ERROR] new entry';
        await tester.pump(const Duration(seconds: 5));
        await _wait(tester, find.text('new entry'));
        expect(find.text('fixture acktier log line'), findsNothing);
        expect(find.text('while paused'), findsNothing);
        await _tab(tester, strings.ackTierOverviewTab);
        final afterLogs = logRequests();
        await tester.pump(const Duration(seconds: 5));
        expect(logRequests(), afterLogs);
        expect(find.text('最近事件'), findsNothing);
        expect(find.textContaining('new entry'), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        transport.close();
        await tester.runAsync(fixture.close);
      }
    },
  );

  testWidgets('open mesh dialogs follow the host theme without losing input', (
    tester,
  ) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await _pumpMesh(tester, const Size(1120, 800));
    await _openPairDialog(tester);
    final url = find.byKey(const ValueKey('acktier-trusted-pair-url'));
    await tester.enterText(url, 'https://center.example.test');
    for (final brightness in [Brightness.dark, Brightness.light]) {
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final context = tester.element(url);
      expect(Theme.of(context).brightness, brightness);
      final tokens = AckwrapTokens.of(context);
      expect(tokens.dark, brightness == Brightness.dark);
      expect(tokens.glass, isTrue);
      expect(
        tester.widget<Dialog>(find.byType(Dialog)).backgroundColor,
        tokens.elevated,
      );
      expect(
        tester.widget<TextField>(url).controller!.text,
        'https://center.example.test',
      );
    }
  });

  testWidgets('invalid mesh pairing keeps the field and error in view', (
    tester,
  ) async {
    await _pumpMesh(tester, const Size(800, 400), mobile: true, scale: 1.5);
    await _openPairDialog(tester);
    final url = find.byKey(const ValueKey('acktier-trusted-pair-url'));
    final code = find.byKey(const ValueKey('acktier-trusted-pair-code'));
    await tester.enterText(url, 'https://center.example.test');
    await tester.enterText(code, '123456');
    await _action(tester, strings.ackTierTrustedPairSubmit, inDialog: true);
    final error = find.text(strings.ackTierTrustedPairInvalidCode);
    await _wait(tester, error);
    final viewport = tester.getRect(
      find.ancestor(of: code, matching: find.byType(Scrollable)).first,
    );
    final field = tester.getRect(code);
    expect(viewport.intersect(field), field);
    expect(code.hitTestable(), findsOneWidget);
    expect(error.hitTestable(), findsOneWidget);
    expect(tester.widget<TextField>(code).controller!.text, '123456');

    await tester.enterText(url, 'not-a-url');
    await _action(tester, strings.ackTierTrustedPairSubmit, inDialog: true);
    final urlError = find.text(strings.ackTierInvalidUrl);
    await _wait(tester, urlError);
    expect(error, findsNothing);
    expect(urlError.hitTestable(), findsOneWidget);
    expect(url.hitTestable(), findsOneWidget);
  });

  for (final state in ['stopped', 'error']) {
    testWidgets('compact mesh toolbar fits large text when $state', (
      tester,
    ) async {
      await _pumpMesh(
        tester,
        const Size(360, 740),
        mobile: true,
        scale: 2,
        state: state,
      );
      final toolbar = find.byKey(const ValueKey('acktier-toolbar'));
      final actions = find.descendant(
        of: toolbar,
        matching: find.byType(AckwrapActionButton),
      );
      await _wait(tester, actions);
      expect(actions, findsNWidgets(state == 'error' ? 2 : 1));
      final bounds = tester.getRect(toolbar);
      for (final action in actions.evaluate()) {
        final button = find.byWidget(action.widget);
        final rect = tester.getRect(button);
        expect(bounds.intersect(rect), rect);
        expect(button.hitTestable(), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'trusted center pairing and unbinding dynamically reveals and hides policy tab on mobile width',
    (tester) async {
      _language(const Locale('zh'));
      _size(tester, const Size(390, 780));
      final fixture = (await tester.runAsync(_Fixture.open))!
        ..configured = false
        ..trustedSupported = true;
      final transport = fixture.connect();
      try {
        await tester.pumpWidget(
          _meshWorkspace(AckTierPage(api: AckTierApi(transport))),
        );
        await _wait(tester, find.byKey(const ValueKey('acktier-toolbar')));
        expect(find.byKey(const ValueKey('acktier-tab-policy')), findsNothing);
        expect(_selectedTab(tester), '概览');

        await _tab(tester, strings.ackTierConfigTab);
        final pairButton = find.byKey(
          const ValueKey('acktier-trusted-pair-open'),
        );
        await _wait(tester, pairButton);
        await _tap(tester, pairButton);

        final urlField = find.byKey(const ValueKey('acktier-trusted-pair-url'));
        final codeField = find.byKey(
          const ValueKey('acktier-trusted-pair-code'),
        );
        await _wait(tester, urlField);
        await tester.enterText(urlField, 'https://center.example.test');
        await tester.enterText(codeField, 'short-code');
        await _action(tester, strings.ackTierTrustedPairSubmit, inDialog: true);
        await _wait(tester, find.text(strings.ackTierTrustedPairInvalidCode));

        const validCode = '1234567890abcdef1234567890abcdef';
        await tester.enterText(codeField, validCode);
        await _action(tester, strings.ackTierTrustedPairSubmit, inDialog: true);

        await _wait(tester, find.byKey(const ValueKey('acktier-tab-policy')));
        await _wait(tester, find.byType(tier.TrustedAclStudio));
        expect(_selectedTab(tester), strings.ackTierPolicy);
        expect(fixture.trustedPaired, isTrue);
        expect(fixture.trustedServerUrl, 'https://center.example.test');
        expect(
          jsonDecode(
            fixture.calls
                .singleWhere((c) => c.path.endsWith('/trusted-node/pair'))
                .body,
          ),
          {'serverUrl': 'https://center.example.test', 'code': validCode},
        );
        _expectNoExit();

        await _tab(tester, strings.ackTierConfigTab);
        await _wait(tester, find.text(strings.ackTierTrustedPairedBadge));
        await _tap(
          tester,
          find.byKey(const ValueKey('acktier-trusted-unbind')),
        );
        await _action(tester, strings.ackTierTrustedUnbind, inDialog: true);
        await _wait(tester, find.text(strings.ackTierEnrollmentDeleted));

        expect(find.byKey(const ValueKey('acktier-tab-policy')), findsNothing);
        expect(_selectedTab(tester), '概览');
        expect(fixture.trustedPaired, isFalse);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        transport.close();
        await tester.runAsync(fixture.close);
      }
    },
  );

  testWidgets(
    'P2P ordinary member hides policy tab while P2P admin edits ACL and members with compact mobile tables',
    (tester) async {
      _language(const Locale('zh'));
      _size(tester, const Size(390, 780));
      final fixture = (await tester.runAsync(_Fixture.open))!
        ..configured = false
        ..p2pSaved = true
        ..p2pAdmin = false
        ..meshState = 'running';
      final transport = fixture.connect();
      try {
        await tester.pumpWidget(
          _meshWorkspace(AckTierPage(api: AckTierApi(transport))),
        );
        await _wait(tester, find.byType(tier.LocalNodeOverview));
        expect(find.byKey(const ValueKey('acktier-tab-policy')), findsNothing);
        expect(
          tester
              .widget<tier.LocalNodeOverview>(
                find.byType(tier.LocalNodeOverview),
              )
              .onOpenPolicy,
          isNull,
        );

        fixture
          ..p2pAdmin = true
          ..p2pPendingJoins = [
            {
              'nodeKey': 'cd' * 32,
              'hostname': 'mobile-joiner',
              'requestedAt': '2026-12-13T08:00:00Z',
            },
          ];
        await _action(tester, strings.refresh);
        await _wait(tester, find.byKey(const ValueKey('acktier-tab-policy')));

        await _tab(tester, strings.ackTierPolicy);
        await _wait(
          tester,
          find.byKey(const ValueKey('acktier-p2p-rule-table')),
        );
        expect(find.byType(AckwrapMobileTable), findsOneWidget);

        await _tap(tester, find.text('快捷场景向导'));
        await _wait(tester, find.text('全网互联放行'));
        await _action(tester, strings.add, inDialog: true);
        await _wait(tester, find.text(strings.ackTierP2PUnsavedChanges));

        await _tap(
          tester,
          find.byKey(const ValueKey('acktier-p2p-publish-policy')),
        );
        await _wait(tester, find.text(strings.ackTierP2PPolicyPublished));
        final publishedCall = fixture.calls.lastWhere(
          (c) => c.path.endsWith('/p2p/policy') && c.body.isNotEmpty,
        );
        final payload = jsonDecode(publishedCall.body) as Map<String, dynamic>;
        expect(payload['networkId'], 'fixture-network');
        expect(payload['expectedVersion'], '1');
        expect((payload['policy'] as Map)['acl']['acls'], isNotEmpty);

        await _tap(
          tester,
          find.byKey(const ValueKey('acktier-p2p-tab-members')),
        );
        await _wait(
          tester,
          find.byKey(const ValueKey('acktier-p2p-pending-table')),
        );
        expect(find.text('mobile-joiner'), findsOneWidget);
        await _tap(
          tester,
          find.byKey(ValueKey('acktier-p2p-approve-${'cd' * 32}')),
        );
        await _wait(tester, find.text(strings.ackTierP2PMemberApproved));
        expect(
          fixture.calls.any((c) => c.path.endsWith('/p2p/approve')),
          isTrue,
        );
        expect(
          find.byKey(const ValueKey('acktier-p2p-members-table')),
          findsOneWidget,
        );

        await _action(tester, strings.ackTierStop);
        await _wait(
          tester,
          find.widgetWithText(AckwrapActionButton, strings.ackTierP2PResume),
        );
        expect(find.byKey(const ValueKey('acktier-tab-policy')), findsNothing);
        expect(_selectedTab(tester), '概览');
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        transport.close();
        await tester.runAsync(fixture.close);
      }
    },
  );
}

class _TestFiles extends AckTierFiles {
  String authorization = '{"seed":"fixture-owner-key"}';

  @override
  Future<String?> readAuthorization() async => authorization;
}

typedef _Call = ({String path, String body, String? revision});

class _Fixture {
  _Fixture(this.server);

  static const token = 'fixture-acktier-token';
  static const _mesh = '/api/v1/acktier';
  static const _center = '$_mesh/center';
  static const _policy = '$_center/policy';
  static const version = '18446744073709551615';
  static const revision = '2026-11-27T02:34:56.123456789Z';
  static const updatedRevision = '2026-11-27T02:35:00.123456789Z';
  static const _expiration = '2099-01-02T03:04:05Z';
  static const _policyPrefix =
      '{"members":[{"id":$version,"nodeKey":"fixture-member-key","name":"Fixture device"}],"acl":';
  static const policySource =
      '$_policyPrefix'
      '{"hosts":{"nas":"192.0.2.20","dns":"192.0.2.53"},"groups":{"group:ops":["Fixture device"]},"acls":['
      '{"action":"accept","proto":"tcp","src":["group:ops"],"dst":["nas:443"]},'
      '{"action":"drop","proto":"udp","src":["*"],"dst":["*:5353"]},'
      '{"action":"accept","proto":"icmp","src":["*"],"dst":["*:*"]}]}}';
  String? savedAcl;
  bool aclConflict = false;
  static const signedSource =
      '{"payload":"Zml4dHVyZS1wYXlsb2Fk", "signature":"Zml4dHVyZS1zaWc="}';
  static const privateError = 'fixture raw diagnostic must be hidden';
  static const joinKey = 'fixture-generated-enrollment-key';

  final HttpServer server;
  final calls = <_Call>[];
  bool configured = true;
  bool failStart = false;
  bool awaitingApproval = false;
  bool failStatus = false;
  bool joinPending = false;
  bool published = false;
  bool hasDraft = true;
  bool sourceAvailable = false;
  String? keyLabel;
  bool keyRevoked = false;
  String meshState = 'stopped';
  bool p2pSaved = false;
  bool p2pAdmin = false;
  int unauthorized = 0;
  String lastPeerTransport = '';
  String lastPeerRelay = 'auto';
  List<Object?> hops = [];
  bool authorized = true;
  bool rejectRelay = false;
  String logs = 'fixture acktier log line';
  String savedServerUrl = '';
  Map<String, Object?> savedListeners = {
    'udp': '0.0.0.0:0',
    'hy2': '',
    'anytls': '',
    'tcp': '',
  };
  bool trustSaved = false;
  bool enrollmentDeleted = false;
  bool trustedSupported = false;
  bool trustedPaired = false;
  String trustedServerUrl = '';
  int trustedVersion = 1;
  Map<String, Object?> trustedPolicy = jsonDecode(policySource);
  List<Map<String, Object?>> p2pPendingJoins = [];
  int p2pPolicyVersion = 1;
  Map<String, Object?> p2pPolicyDoc = {
    'members': [
      {
        'id': 1,
        'nodeKey': 'ab' * 32,
        'name': 'admin-node',
        'ipv4': '10.77.0.1',
        'tags': ['tag:admin'],
      },
      {
        'id': 2,
        'nodeKey': 'ef' * 32,
        'name': 'peer-node',
        'ipv4': '10.77.0.2',
        'tags': <String>[],
      },
    ],
    'acl': {
      'groups': <String, Object?>{},
      'hosts': <String, Object?>{},
      'acls': [
        {
          'action': 'accept',
          'proto': 'tcp',
          'src': ['*'],
          'dst': ['*:443'],
        },
      ],
    },
  };

  Uri get endpoint => Uri(scheme: 'http', host: '127.0.0.1', port: server.port);
  Iterable<_Call> get signedCalls => calls.where(
    (call) => const {
      '$_policy/authorization',
      '$_policy/authorization/preview',
    }.contains(call.path),
  );

  AckwrapApi connect() => AckwrapApi(baseUri: endpoint, token: token);
  Future<void> close() => server.close(force: true);

  static Future<_Fixture> open() async {
    final fixture = _Fixture(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    fixture.server.listen(fixture._serve);
    return fixture;
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    final path = request.uri.path;
    final body = await utf8.decoder.bind(request).join();
    final draftRevision = request.uri.queryParameters['revision'];
    calls.add((path: path, body: body, revision: draftRevision));
    response.headers.contentType = ContentType.json;
    if (request.headers.value(HttpHeaders.authorizationHeader) !=
        'Bearer $token') {
      unauthorized++;
      response.statusCode = HttpStatus.unauthorized;
      await response.close();
      return;
    }
    if (path == '$_policy/drafts/draft/export') {
      response.write('$policySource\n');
      await response.close();
      return;
    }
    final result = switch ((request.method, path)) {
      ('GET', '/api/v1/runtime') => {
        'core_mode': 'embedded',
        'platform': 'windows',
        'status': 'stopped',
      },
      ('GET', '/api/v1/runtime/summary') => {
        'monthly_traffic': {'upload_bytes': 0, 'download_bytes': 0},
      },
      ('GET', '/api/v1/config/status') => {'has_config': true},
      ('GET', '/api/v1/settings/inbound-mode') => {'mode': 'mixed'},
      ('GET', '/api/v1/settings/proxy-mode') => {'mode': 'rule'},
      ('GET', _mesh) =>
        failStatus ? _error(response, 500, 'status_failed') : _status(),
      ('POST', '$_mesh/start') => _start(response),
      ('POST', '$_mesh/stop') => _stop(),
      ('POST', '$_mesh/restart') => _status(),
      ('POST', '$_mesh/p2p/init') => _p2pStart(admin: true),
      ('POST', '$_mesh/p2p/join') => _p2pStart(admin: false, pending: true),
      ('POST', '$_mesh/p2p/resume') => _p2pStart(admin: p2pAdmin),
      ('POST', '$_mesh/p2p/invite') => {'invite': 'acktier-p2p://v1/fixture'},
      ('POST', '$_mesh/p2p/approve') => _p2pApprove(body),
      ('POST', '$_mesh/p2p/revoke') => _p2pRevoke(body),
      ('GET', '$_mesh/p2p/policy') => {
        'networkId': 'fixture-network',
        'version': p2pPolicyVersion,
        'versionText': '$p2pPolicyVersion',
        'expiresAt': _expiration,
        'policy': p2pPolicyDoc,
      },
      ('PUT', '$_mesh/p2p/policy') => _p2pPublishPolicy(response, body),
      ('DELETE', '$_mesh/p2p/enrollment') => _p2pDelete(),
      ('GET', '$_mesh/trusted-node') =>
        trustedSupported
            ? {
                'supported': true,
                'paired': trustedPaired,
                'versionText': trustedPaired ? '$trustedVersion' : '',
                'expiresAt': trustedPaired ? _expiration : '',
                'serverUrl': trustedPaired ? trustedServerUrl : '',
                'policy': trustedPaired ? trustedPolicy : null,
                'trust': trustedPaired
                    ? {'publicKey': 'a' * 64, 'minimumVersion': 1}
                    : null,
              }
            : _error(response, HttpStatus.notFound, 'fixture_not_found'),
      ('POST', '$_mesh/trusted-node/pair') => _pairTrusted(body),
      ('PUT', '$_mesh/trusted-node/policy') => _publishTrusted(body),
      ('POST', '$_mesh/trusted-node/renew') => {'ok': true},
      ('GET', '$_mesh/trusted-node/requests') => {'ok': true, 'items': []},
      ('GET', '$_mesh/trusted-node/nodes') => {'ok': true, 'items': []},
      ('GET', '$_mesh/trusted-node/keys') => {'ok': true, 'items': []},
      ('GET', '$_mesh/overview') => {
        'daemonRunning': meshState == 'running',
        'selfHostname': 'host-alias',
        'mesh': {
          'peerRelayedBytes': 567,
          'routes': [
            {
              'targetName': 'fixture-peer',
              'hopChain': ['desktop-node', 'fixture-peer'],
            },
          ],
        },
        if (meshState == 'running')
          'status': {
            'state': 'Running',
            'networkAuthorized': authorized,
            'selfName': 'desktop-node',
            'selfNodeKey': 'short-id',
            'selfNodePublicKey': 'ab' * 32,
            'ipv4': '10.77.0.1',
            'gatewayProxiedPkts': 12345,
            'aclDroppedIn': 12,
            'aclDroppedOut': 5,
            'tunName': 'acktier',
            'icmpSimulation': {'enabled': true, 'minMs': 15, 'maxMs': 25},
            'exitNode': '10.77.0.3',
            'selfIsExitNode': true,
            'exitNodeWarning': 'fixture-exit-warning',
            'exitConflictPending': 'fixture-peer',
            'exitUpstream': {'type': 'socks5'},
            'exitNodeState': lastPeerRelay == 'auto'
                ? 'connecting'
                : 'reachable',
            'activeProtocols': {'udp': '0.0.0.0:41234', 'hy2': '0.0.0.0:41235'},
            'peers': [
              {
                'name': 'fixture-peer',
                'nodePublicKey': 'pk-fixture-peer',
                'nodeKey': 'peer-id',
                'ipv4': '10.77.0.2',
                'online': true,
                'approvedRoutes': ['::/0', '192.0.2.0/24'],
                'allowedIPs': ['0.0.0.0/0', '10.77.0.2/32'],
                if (hops.isNotEmpty) 'peerRelayHops': hops,
                'peerTransport': lastPeerTransport.isEmpty
                    ? 'udp'
                    : lastPeerTransport,
                'peerRelay': lastPeerRelay,
                'activePath': lastPeerRelay == 'auto'
                    ? 'direct-udp'
                    : 'peer-relay',
                'pathHops': [
                  if (lastPeerRelay == 'auto')
                    {
                      'from': 'desktop-node',
                      'to': 'fixture-peer',
                      'protocol': 'udp',
                    }
                  else ...[
                    {
                      'from': 'desktop-node',
                      'to': 'fixture-relay',
                      'toKey': 'pk-fixture-relay',
                      'protocol': 'udp',
                    },
                    {
                      'from': 'fixture-relay',
                      'to': 'fixture-peer',
                      'toKey': 'pk-fixture-peer',
                      'protocol': 'tcp',
                    },
                  ],
                ],
                'rttMillis': lastPeerRelay == 'auto' ? 12.4 : 0,
                'lossRate': 0.0,
                'rxBytes': 1024,
                'txBytes': 2048,
              },
              {
                'name': 'fixture-relay',
                'nodePublicKey': 'pk-fixture-relay',
                'nodeKey': 'relay-id',
                'rxBytes': 128,
                'txBytes': 256,
                'approvedRoutes': ['0.0.0.0/0'],
                'ipv4': '10.77.0.3',
                'online': true,
                'canRelay': true,
              },
              {
                'name': 'fixture-hop',
                'nodePublicKey': 'pk-fixture-hop',
                'nodeKey': 'hop-id',
                'rxBytes': 64,
                'txBytes': 32,
                'online': true,
                'canRelay': true,
              },
            ],
          },
      },
      ('GET', '$_mesh/preferences') => {
        'server_url': savedServerUrl,
        'hostname': 'desktop-node',
        'udp_listen': '0.0.0.0:0',
        'allow_insecure_http': false,
        'enable_upnp': true,
        'enable_lan_discovery': true,
        'relay_mode': 'off',
        'relay_max_mbps': 0,
        'owner_trust_configured': trustSaved,
        'transport_listeners': savedListeners,
      },
      ('PUT', '$_mesh/preferences') => _savePrefs(body),
      ('PUT', '$_mesh/transport-listeners') => _saveListeners(body),
      ('PUT', '$_mesh/trust') => _saveTrust(),
      ('PUT', '$_mesh/peer-transport') => _savePeerTransport(body),
      ('PUT', '$_mesh/peer-relay') =>
        rejectRelay
            ? _error(response, 500, 'ACKTIER_DIAGNOSTIC_FAILED')
            : _savePeerRelay(body),
      ('DELETE', '$_mesh/enrollment') => _deleteEnrollment(),
      ('POST', '$_mesh/ping') => {
        'targetName': 'fixture-peer',
        'targetIP': '10.77.0.2',
        'rttMillis': 12,
        'via': 'udp',
      },
      ('POST', '$_mesh/netcheck') => {
        'relayConnected': true,
        'candidateCount': 17,
        'candidates': [],
      },
      ('GET', '$_mesh/dns') => {'fqdn': 'peer.mesh', 'ipv4': '10.77.0.2'},
      ('POST', '$_mesh/network-change') => {'ok': true},
      ('GET', '$_mesh/logs') => {'logs': logs},
      ('GET', _center) =>
        configured
            ? {
                'status': 'available',
                'nodes': [
                  {
                    'id': version,
                    'name': 'Fixture center device',
                    'online': true,
                  },
                ],
              }
            : {'status': 'unconfigured'},
      ('GET', '$_center/requests') => [
        {
          'node_key': 'fixture-request-public-key',
          'hostname': 'Fixture new device',
          'routes': ['::/0', '192.0.2.0/24', '198.51.100.0/24'],
        },
      ],
      ('GET', '$_center/keys') => [
        if (keyLabel != null)
          {
            'id': 'join-key',
            'label': keyLabel,
            'revoked': keyRevoked,
            'used_count': 0,
          },
      ],
      ('POST', '$_center/keys') => _createKey(body),
      ('DELETE', '$_center/keys/join-key') => {'success': keyRevoked = true},
      ('GET', '$_policy/active') => {
        'hasActive': published,
        if (published) ...{
          'authorization': {'version': version, 'expiresAt': _expiration},
          'policySourceAvailable': sourceAvailable,
          'policy': jsonDecode(policySource),
          'rules': [
            {
              'action': 'accept',
              'proto': 'tcp',
              'src': ['0.0.0.0/0（全部）'],
              'dst': ['192.0.2.20/32'],
              'ports': '8443',
            },
          ],
        },
      },
      ('GET', '$_policy/drafts') => [if (hasDraft) _draftInfo],
      ('POST', '$_policy/drafts') ||
      ('GET', '$_policy/drafts/draft') ||
      ('POST', '$_policy/drafts/draft/members') => _draft(),
      ('POST', '$_policy/drafts/draft/acl') =>
        aclConflict
            ? _error(response, HttpStatus.conflict, 'draft_changed')
            : _saveAcl(body),
      ('PUT', '$_policy/drafts/draft') => _error(
        response,
        HttpStatus.conflict,
        'draft_changed',
      ),
      ('POST', '$_policy/validate') => {'valid': true, 'baseStale': false},
      ('GET', '$_center/authorization') =>
        published
            ? {'version': version, 'expires_at': _expiration}
            : <String, Object?>{},
      ('POST', '$_policy/authorization/preview') => {
        'valid': true,
        'idempotent': false,
        'authorization': {'version': version, 'expiresAt': _expiration},
        'diff': {
          'removed': [
            {'name': 'Fixture removed member'},
          ],
          'rulesSame': true,
        },
      },
      ('POST', '$_policy/authorization') => _publish(),
      ('GET', '$_policy/authorization/history') => [
        if (published)
          {'version': version, 'expiresAt': _expiration, 'active': true},
      ],
      ('GET', '$_policy/authorization/history/$version') => {
        'version': version,
        'rules': [],
      },
      _ => _error(response, HttpStatus.notFound, 'fixture_not_found'),
    };
    response.write(jsonEncode(result));
    await response.close();
  }

  Map<String, Object?> _start(HttpResponse response) {
    if (awaitingApproval) {
      joinPending = true;
      return _error(response, HttpStatus.conflict, 'ACKTIER_AWAITING_OWNER');
    }
    if (failStart) {
      failStart = false;
      meshState = 'error';
      return _error(
        response,
        HttpStatus.internalServerError,
        'ACKTIER_START_FAILED',
      );
    }
    meshState = 'running';
    return _status();
  }

  Map<String, Object?> _stop() {
    meshState = 'stopped';
    return _status();
  }

  Map<String, Object?> _savePrefs(String body) {
    final fields = jsonDecode(body) as Map<String, Object?>;
    savedServerUrl = (fields['server_url'] as String?) ?? '';
    return {
      'server_url': savedServerUrl,
      'hostname': fields['hostname'] ?? '',
      'udp_listen': '0.0.0.0:0',
      'allow_insecure_http': fields['allow_insecure_http'] ?? false,
      'enable_upnp': fields['enable_upnp'] ?? true,
      'enable_lan_discovery': fields['enable_lan_discovery'] ?? true,
      'relay_mode': fields['relay_mode'] ?? 'off',
      'relay_max_mbps': fields['relay_max_mbps'] ?? 0,
      'owner_trust_configured': trustSaved,
      'transport_listeners': savedListeners,
    };
  }

  Map<String, Object?> _saveListeners(String body) {
    savedListeners = jsonDecode(body) as Map<String, Object?>;
    return {'ok': true};
  }

  Map<String, Object?> _saveTrust() {
    trustSaved = true;
    return {'ok': true};
  }

  Map<String, Object?> _savePeerRelay(String body) {
    final payload = jsonDecode(body) as Map<String, Object?>;
    expect(payload['peer'], 'pk-fixture-peer');
    lastPeerRelay = payload['peerRelay'] as String;
    hops = payload['hops'] as List<Object?>? ?? [];
    return {'ok': true};
  }

  Map<String, Object?> _savePeerTransport(String body) {
    final fields = jsonDecode(body) as Map<String, Object?>;
    lastPeerTransport = (fields['protocol'] as String?) ?? '';
    return {'ok': true};
  }

  Map<String, Object?> _deleteEnrollment() {
    enrollmentDeleted = true;
    meshState = 'stopped';
    savedServerUrl = '';
    trustSaved = false;
    trustedPaired = false;
    trustedServerUrl = '';
    return {'ok': true, 'trustedNodeReset': trustedSupported};
  }

  Map<String, Object?> _pairTrusted(String body) {
    final payload = jsonDecode(body) as Map<String, Object?>;
    trustedPaired = true;
    trustedServerUrl = payload['serverUrl'] as String;
    return {'ok': true};
  }

  Map<String, Object?> _publishTrusted(String body) {
    final payload = jsonDecode(body) as Map<String, Object?>;
    trustedPolicy = payload['policy'] as Map<String, Object?>;
    trustedVersion++;
    return {'ok': true};
  }

  Map<String, Object?> _p2pApprove(String body) {
    final payload = jsonDecode(body) as Map<String, Object?>;
    final key = payload['nodeKey'] as String;
    final match = p2pPendingJoins
        .where((item) => item['nodeKey'] == key)
        .toList();
    p2pPendingJoins = p2pPendingJoins
        .where((item) => item['nodeKey'] != key)
        .toList();
    final members = List<Object?>.from(p2pPolicyDoc['members'] as List);
    members.add({
      'id': members.length + 1,
      'nodeKey': key,
      'name': match.isNotEmpty ? match.first['hostname'] : 'joined-peer',
      'ipv4': '10.77.0.${members.length + 1}',
      'tags': <String>[],
    });
    p2pPolicyDoc = {...p2pPolicyDoc, 'members': members};
    p2pPolicyVersion++;
    return _p2pInfo();
  }

  Map<String, Object?> _p2pRevoke(String body) {
    final payload = jsonDecode(body) as Map<String, Object?>;
    final key = payload['nodeKey'] as String;
    final members = (p2pPolicyDoc['members'] as List)
        .whereType<Map<String, Object?>>()
        .where((m) => m['nodeKey'] != key)
        .toList();
    p2pPolicyDoc = {...p2pPolicyDoc, 'members': members};
    p2pPolicyVersion++;
    return _p2pInfo();
  }

  Map<String, Object?> _p2pPublishPolicy(HttpResponse response, String body) {
    final payload = jsonDecode(body) as Map<String, Object?>;
    if (payload['networkId'] != 'fixture-network' ||
        payload['expectedVersion'] != '$p2pPolicyVersion') {
      return _error(
        response,
        HttpStatus.conflict,
        'ACKTIER_P2P_POLICY_CONFLICT',
      );
    }
    p2pPolicyDoc = payload['policy'] as Map<String, Object?>;
    p2pPolicyVersion++;
    return _p2pInfo();
  }

  Map<String, Object?> _p2pStart({required bool admin, bool pending = false}) {
    p2pAdmin = admin;
    p2pSaved = true;
    meshState = pending ? 'reconnecting' : 'running';
    return _p2pInfo();
  }

  Map<String, Object?> _p2pDelete() {
    p2pSaved = false;
    return {'ok': true};
  }

  Map<String, Object?> _p2pInfo() => {
    'enabled': true,
    'networkId': 'fixture-network',
    'isAdmin': p2pAdmin,
    'pendingApproval': meshState == 'reconnecting',
    'policyVersion': p2pPolicyVersion,
    if (p2pPendingJoins.isNotEmpty) 'pendingJoins': p2pPendingJoins,
  };

  Map<String, Object?> _status() => {
    'status': meshState,
    if (p2pSaved) 'p2p_saved': true,
    if (p2pSaved && meshState != 'stopped') ...{
      'decentralized': _p2pInfo(),
      if (meshState == 'reconnecting') ...{
        'mode': 'standalone',
        'awaiting_authorization': true,
      },
    },
    if (joinPending) 'awaiting_authorization': true,
    if (meshState == 'running') ...{
      'mode': 'standalone',
      'interface_name': 'acktier',
    },
    if (meshState == 'error') 'error': privateError,
  };

  Map<String, Object?> _publish() {
    published = true;
    return {'version': version, 'idempotent': false};
  }

  Map<String, Object?> _createKey(String body) {
    final fields = jsonDecode(body) as Map<String, Object?>;
    keyLabel = fields['label'] as String;
    return {'id': 'join-key', 'key': joinKey};
  }

  static const _draftInfo = {
    'id': 'draft',
    'name': 'Fixture draft',
    'updatedAt': revision,
  };

  Map<String, Object?> _saveAcl(String body) {
    savedAcl = body;
    return _draft();
  }

  Map<String, Object?> _draft() {
    final source = savedAcl == null ? policySource : '$_policyPrefix$savedAcl}';
    return {
      'draft': {
        ..._draftInfo,
        if (savedAcl != null) 'updatedAt': updatedRevision,
        'policy': jsonDecode(source),
      },
      'policyJSON': source,
      'analysis': {'valid': true, 'baseStale': false},
    };
  }

  Map<String, Object?> _error(HttpResponse response, int status, String code) {
    response.statusCode = status;
    return {
      'error': {'code': code, 'message': privateError},
    };
  }
}

void _language(Locale locale) {
  final previous = desktopLocale;
  initializeDesktopLanguage([locale], preferred: locale);
  addTearDown(() => initializeDesktopLanguage([previous], preferred: previous));
}

Future<void> _pumpMesh(
  WidgetTester tester,
  Size size, {
  bool mobile = false,
  double scale = 1,
  String state = 'stopped',
}) async {
  _language(const Locale('en'));
  _size(tester, size);
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final fixture = (await tester.runAsync(_Fixture.open))!
    ..meshState = state
    ..configured = false
    ..trustedSupported = true;
  final transport = fixture.connect();
  addTearDown(() async {
    transport.close();
    await fixture.close();
  });
  ThemeData theme(Brightness brightness) => ackwrapTheme(
    brightness,
    glass: true,
    platform: mobile ? TargetPlatform.android : TargetPlatform.windows,
    density: mobile ? AckwrapDensity.mobile : AckwrapDensity.compact,
  );
  await tester.pumpWidget(
    MaterialApp(
      locale: desktopLocale,
      localizationsDelegates: desktopLocalizationDelegates,
      supportedLocales: supportedDesktopLocales,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      builder: (_, child) => AckwrapToastHost(child: child!),
      home: Scaffold(
        body: WorkspacePageInsets(
          value: mobile
              ? const EdgeInsets.fromLTRB(10, 8, 10, 12)
              : WorkspacePageInsets.forWidth(size.width),
          child: AckTierPage(api: AckTierApi(transport)),
        ),
      ),
    ),
  );
  await _wait(tester, find.byKey(const ValueKey('acktier-toolbar')));
}

Future<void> _openPairDialog(WidgetTester tester) async {
  await _tab(tester, strings.ackTierConfigTab);
  await _tap(tester, find.byKey(const ValueKey('acktier-trusted-pair-open')));
  await _wait(tester, find.byKey(const ValueKey('acktier-trusted-pair-url')));
}

Widget _meshWorkspace(
  AckTierPage page, {
  bool dark = false,
  bool glass = false,
}) => MaterialApp(
  locale: desktopLocale,
  localizationsDelegates: desktopLocalizationDelegates,
  theme: glass
      ? ackwrapTheme(
          Brightness.light,
          glass: true,
          platform: TargetPlatform.windows,
        )
      : ThemeData(
          platform: TargetPlatform.windows,
          brightness: dark ? Brightness.dark : Brightness.light,
        ),
  supportedLocales: supportedDesktopLocales,
  builder: (_, child) => AckwrapToastHost(child: child!),
  home: Scaffold(body: page),
);

void _expectNoExit() {
  expect(
    find.textContaining(
      RegExp(r'exit|socks5|出口|0\.0\.0\.0/0|::/0', caseSensitive: false),
    ),
    findsNothing,
  );
}

Finder get _meshTabs => find.descendant(
  of: find.byKey(const ValueKey('acktier-tabs')),
  matching: find.byType(AckwrapChoice),
);

Future<void> _tab(WidgetTester tester, String label) =>
    _tap(tester, find.descendant(of: _meshTabs, matching: find.text(label)));

Future<void> _policyTab(WidgetTester tester, String label) => _tap(
  tester,
  find.descendant(
    of: find.byKey(const ValueKey('acktier-policy-tabs')),
    matching: find.byWidgetPredicate(
      (w) => w is Tab && w.text!.startsWith(label),
    ),
  ),
);

String? _selectedTab(WidgetTester tester) {
  return tester
      .widgetList<AckwrapChoice>(_meshTabs)
      .singleWhere((tab) => tab.selected)
      .label;
}

Future<void> _refreshCenterList(WidgetTester tester) => _tap(
  tester,
  find.descendant(
    of: find
        .ancestor(
          of: find.byKey(const ValueKey('acktier-policy-tabs')),
          matching: find.byType(Card),
        )
        .first,
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is AckwrapActionButton &&
          widget.label == strings.refresh &&
          widget.onPressed != null,
    ),
  ),
);

Future<void> _cockpitInput(
  WidgetTester tester,
  String label,
  String text,
) async {
  final field = find.descendant(
    of: find.byWidgetPredicate(
      (w) => w is tier.CockpitField && w.label == label,
    ),
    matching: find.byType(EditableText),
  );
  await _wait(tester, field);
  await tester.ensureVisible(field);
  await tester.enterText(field, text);
  await tester.pump();
}

void _size(WidgetTester tester, Size size) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Future<void> _enter(WidgetTester tester, String label, String value) async {
  final field = find.byKey(ValueKey('advanced-field-$label'));
  await _wait(tester, field);
  await tester.ensureVisible(field);
  await tester.enterText(field, value);
  await tester.pump();
}

TextField _field(WidgetTester tester, String label) =>
    tester.widget<TextField>(find.byKey(ValueKey('advanced-field-$label')));

Future<void> _action(
  WidgetTester tester,
  String label, {
  bool inDialog = false,
}) {
  final button = find.byWidgetPredicate(
    (widget) =>
        (widget is AckwrapActionButton &&
            widget.label == label &&
            widget.onPressed != null) ||
        (widget is AckwrapIconAction &&
            widget.label == label &&
            widget.onPressed != null),
    description: 'Enabled action "$label"',
  );
  return _tap(
    tester,
    inDialog
        ? find.descendant(of: find.byType(AckwrapDialog), matching: button)
        : button,
  );
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await _wait(tester, target);
  await Scrollable.ensureVisible(tester.element(target), alignment: .5);
  await tester.pump(const Duration(milliseconds: 250));
  await tester.tap(target);
  // Let loopback requests (including the periodic status read) run even
  // when the next control is already visible and _wait skips its I/O turn.
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _wait(WidgetTester tester, Finder target) async {
  for (var attempt = 0; attempt < 160; attempt++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (target.evaluate().isNotEmpty) {
      await tester.pump(const Duration(milliseconds: 250));
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
  }
  fail('Missing $target');
}
