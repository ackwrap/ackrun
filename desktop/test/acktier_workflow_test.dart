import 'dart:convert';
import 'dart:io';

import 'package:ackwrap_desktop/acktier_api.dart';
import 'package:ackwrap_desktop/ackwrap_api.dart';
import 'package:ackwrap_desktop/l10n/desktop_language.dart';
import 'package:ackwrap_desktop/ui/acktier/acktier_files.dart';
import 'package:ackwrap_desktop/ui/acktier/acktier_page.dart';
import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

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
        await _wait(tester, find.text(strings.ackTierCenterUnconfigured));
        await _action(tester, strings.ackTierStart);
        await _enter(
          tester,
          strings.ackTierServerUrl,
          'https://mesh.example.test',
        );
        await _enter(tester, strings.ackTierOptionalKey, 'fixture-key');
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
        await _action(tester, strings.ackTierStart);
        expect(
          _field(tester, strings.ackTierServerUrl).controller?.text,
          'https://mesh.example.test',
        );
        expect(
          _field(tester, strings.ackTierTrustFile).controller?.text,
          r'C:\fixture\trust.json',
        );
        expect(
          _field(tester, strings.ackTierOptionalKey).controller?.text,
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
      await _wait(tester, find.text(strings.ackTierCenterUnconfigured));
      await _action(tester, strings.ackTierStart);
      await _enter(
        tester,
        strings.ackTierServerUrl,
        'https://mesh.example.test',
      );
      await _enter(tester, strings.ackTierTrustFile, 'fixture/trust.json');
      await _action(tester, strings.ackTierSubmitJoinRequest, inDialog: true);
      await _wait(tester, find.text(strings.ackTierAwaitingApproval));
      expect(find.text(strings.ackTierSubmitJoinRequest), findsNothing);
      expect(
        jsonDecode(
          fixture.calls.lastWhere((call) => call.path.endsWith('/start')).body,
        ),
        {
          'server_url': 'https://mesh.example.test',
          'owner_trust_file': 'fixture/trust.json',
        },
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
        await _tap(
          tester,
          find.widgetWithText(ChoiceChip, strings.ackTierRequests),
        );
        await _action(tester, strings.ackTierUseRequest);
        await _action(tester, strings.ackTierUseRequest);
        final route = find.widgetWithText(CheckboxListTile, '192.0.2.0/24');
        expect(tester.widget<CheckboxListTile>(route).value, isFalse);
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

        await _tap(
          tester,
          find.widgetWithText(ChoiceChip, strings.ackTierKeys),
        );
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

        await _tap(
          tester,
          find.widgetWithText(ChoiceChip, strings.ackTierPolicy),
        );
        await _action(tester, strings.ackTierOpenPublication);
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
    'local workbench edits peer paths, configures networking, and deletes enrollment',
    (tester) async {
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
        await _wait(tester, find.text('fixture-peer'));
        expect(find.text(strings.ackTierTagCanRelay), findsOneWidget);
        expect(find.text(strings.ackTierTagExitCapable), findsOneWidget);
        expect(find.text(strings.ackTierTagSelectedExit), findsOneWidget);
        expect(find.text(strings.ackTierTagActiveExit), findsNothing);
        expect(find.byTooltip('192.0.2.0/24'), findsOneWidget);
        expect(find.textContaining('12.4 ms'), findsOneWidget);

        final relayDropdown = find.byKey(const ValueKey('peer-relay-fixture-peer'));
        await _tap(tester, relayDropdown);
        await _tap(
          tester,
          find.descendant(
            of: find.byType(DropdownMenuItem<String>),
            matching: find.text('fixture-relay'),
          ).last,
        );
        await _wait(tester, find.textContaining('—UDP→ fixture-relay —TCP→ fixture-peer'));
        expect(fixture.lastPeerRelay, 'pk-fixture-relay');
        expect(find.text(strings.ackTierTagActiveExit), findsOneWidget);
        expect(find.text(strings.ackTierTagSelectedExit), findsNothing);
        expect(find.textContaining('— · 0.0%'), findsWidgets);
        expect(find.textContaining('0.0 ms'), findsNothing);
        await _tap(tester, relayDropdown);
        await _tap(tester, find.text(strings.automatic).last);
        await _wait(tester, find.textContaining('—UDP→ fixture-peer'));
        expect(fixture.lastPeerRelay, 'auto');

        // Switch peer transport protocol
        final protoDropdown = find.byKey(const ValueKey('peer-proto-fixture-peer'));
        await _tap(tester, protoDropdown);
        await _tap(tester, find.text('HY2').last);
        await _wait(tester, find.text(strings.ackTierPeerTransportUpdated));
        expect(fixture.lastPeerTransport, 'hy2');

        // Diagnostics: ping & dns
        await _tap(tester, find.widgetWithText(ChoiceChip, strings.ackTierDiagnosticsTab));
        await _enter(tester, strings.ackTierPingTarget, 'fixture-peer');
        await _action(tester, strings.ackTierPingAction);
        await _wait(tester, find.textContaining('12 ms'));
        await _enter(tester, strings.ackTierDnsQuery, 'peer.mesh');
        await _action(tester, strings.ackTierDnsLookup);
        await _wait(tester, find.textContaining('10.77.0.2'));

        // Config tab: toggle HY2 listener + save config together + import trust + delete enrollment
        await _tap(tester, find.widgetWithText(ChoiceChip, strings.ackTierConfigTab));
        await _tap(tester, find.byKey(const ValueKey('acktier-listener-switch-hy2')));
        await _enter(tester, strings.ackTierServerUrl, 'https://mesh.example.test');
        await _action(tester, strings.ackTierSaveConfig);
        await _wait(tester, find.text(strings.ackTierConfigSaved));
        expect(fixture.savedListeners['hy2'], '0.0.0.0:0');
        expect(fixture.savedServerUrl, 'https://mesh.example.test');

        await _action(tester, strings.ackTierImportTrust);
        final trustInput = find.byKey(const ValueKey('acktier-trust-json-input'));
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
  static const _expiration = '2099-01-02T03:04:05Z';
  static const policySource =
      '{"members":[{"id":$version,"nodeKey":"fixture-member-key","name":"Fixture device"}],"acl":{"acls":[]}}';
  static const signedSource =
      '{"payload":"Zml4dHVyZS1wYXlsb2Fk", "signature":"Zml4dHVyZS1zaWc="}';
  static const privateError = 'fixture raw diagnostic must be hidden';
  static const joinKey = 'fixture-generated-enrollment-key';

  final HttpServer server;
  final calls = <_Call>[];
  bool configured = true;
  bool failStart = false;
  bool awaitingApproval = false;
  bool joinPending = false;
  bool published = false;
  String? keyLabel;
  bool keyRevoked = false;
  String meshState = 'stopped';
  int unauthorized = 0;
  String lastPeerTransport = '';
  String lastPeerRelay = 'auto';
  String savedServerUrl = '';
  Map<String, Object?> savedListeners = {
    'udp': '0.0.0.0:0',
    'hy2': '',
    'anytls': '',
    'tcp': '',
  };
  bool trustSaved = false;
  bool enrollmentDeleted = false;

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
      ('GET', _mesh) => _status(),
      ('POST', '$_mesh/start') => _start(response),
      ('POST', '$_mesh/stop') => _stop(),
      ('POST', '$_mesh/restart') => _status(),
      ('GET', '$_mesh/overview') => {
        'daemonRunning': meshState == 'running',
        if (meshState == 'running')
          'status': {
            'state': 'Running',
            'networkAuthorized': true,
            'selfName': 'desktop-node',
            'ipv4': '10.77.0.1',
            'tunName': 'acktier',
            'exitNode': '10.77.0.3',
            'exitNodeState': lastPeerRelay == 'auto' ? 'connecting' : 'reachable',
            'activeProtocols': {'udp': '0.0.0.0:41234'},
            'peers': [
              {
                'name': 'fixture-peer',
                'nodePublicKey': 'pk-fixture-peer',
                'ipv4': '10.77.0.2',
                'online': true,
                'approvedRoutes': ['::/0', '192.0.2.0/24'],
                'peerTransport': lastPeerTransport.isEmpty ? 'udp' : lastPeerTransport,
                'peerRelay': lastPeerRelay,
                'activePath': lastPeerRelay == 'auto' ? 'direct-udp' : 'peer-relay',
                'pathHops': [
                  if (lastPeerRelay == 'auto')
                    {'from': 'desktop-node', 'to': 'fixture-peer', 'protocol': 'udp'}
                  else ...[
                    {'from': 'desktop-node', 'to': 'fixture-relay', 'protocol': 'udp'},
                    {'from': 'fixture-relay', 'to': 'fixture-peer', 'protocol': 'tcp'},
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
                'ipv4': '10.77.0.3',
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
      ('PUT', '$_mesh/peer-relay') => _savePeerRelay(body),
      ('DELETE', '$_mesh/enrollment') => _deleteEnrollment(),
      ('POST', '$_mesh/ping') => {
        'targetName': 'fixture-peer',
        'targetIP': '10.77.0.2',
        'rttMillis': 12,
        'via': 'udp',
      },
      ('POST', '$_mesh/netcheck') => {'relayConnected': true, 'candidates': []},
      ('GET', '$_mesh/dns') => {'fqdn': 'peer.mesh', 'ipv4': '10.77.0.2'},
      ('POST', '$_mesh/network-change') => {'ok': true},
      ('GET', '$_mesh/logs') => {'logs': 'fixture acktier log line'},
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
          'routes': ['192.0.2.0/24', '198.51.100.0/24'],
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
      ('GET', '$_policy/active') => {'hasActive': false},
      ('GET', '$_policy/drafts') => [_draftInfo],
      ('POST', '$_policy/drafts') ||
      ('GET', '$_policy/drafts/draft') ||
      ('POST', '$_policy/drafts/draft/members') => _draft(),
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
    return {'ok': true};
  }

  Map<String, Object?> _status() => {
    'status': meshState,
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

  Map<String, Object?> _draft() => {
    'draft': {..._draftInfo, 'policy': jsonDecode(policySource)},
    'policyJSON': policySource,
    'analysis': {'valid': true, 'baseStale': false},
  };

  Map<String, Object?> _error(HttpResponse response, int status, String code) {
    response.statusCode = status;
    return {
      'error': {'code': code, 'message': privateError},
    };
  }
}

Widget _meshWorkspace(AckTierPage page) => MaterialApp(
  locale: desktopLocale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: supportedDesktopLocales,
  builder: (_, child) => AckwrapToastHost(child: child!),
  home: Scaffold(body: page),
);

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
        widget is AckwrapActionButton &&
        widget.label == label &&
        widget.onPressed != null,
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
