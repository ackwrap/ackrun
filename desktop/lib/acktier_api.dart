import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:acktier_app/acktier.dart' as tier;

import 'ackwrap_api.dart';
import 'l10n/desktop_language.dart';

part 'acktier_local_models.dart';
part 'acktier_node_backend.dart';
part 'acktier_policy_api.dart';
part 'acktier_policy_models.dart';
part 'acktier_trusted_api.dart';

enum AckTierState {
  running,
  stopped,
  reconnecting,
  error,
  unsupported,
  unknown,
}

typedef AckTierStatus = ({
  AckTierState state,
  String mode,
  String interfaceName,
  bool awaitingAuthorization,
  tier.Json? p2p,
  bool p2pSaved,
});

typedef AckTierDevice = ({
  String id,
  String name,
  String hostname,
  String os,
  String ipv4,
  String ipv6,
  List<String> routes,
  bool online,
  bool revoked,
  DateTime? lastSeen,
});

typedef AckTierJoinRequest = ({
  String nodeKey,
  String hostname,
  String os,
  List<String> routes,
  DateTime? lastSeen,
});

typedef AckTierKey = ({
  String id,
  String label,
  bool reusable,
  bool revoked,
  int usedCount,
  DateTime? expiresAt,
});

typedef AckTierGeneratedKey = ({String id, String value});

class AckTierApi {
  AckTierApi(this._transport);

  final AckwrapApi _transport;
  late final policy = AckTierPolicyApi._(_transport);

  Future<AckTierStatus> status() async =>
      _status(await _transport.callManagement(ManagementRoute.getAckTier));

  Future<AckTierStatus> start({
    required String serverUrl,
    required String authKey,
    required String trustPath,
    String? trustContent,
  }) async {
    if (trustPath.isNotEmpty && trustContent != null) {
      throw ApiException(strings.ackTierInvalidTrust);
    }
    return _status(
      await _transport.callManagement(
        ManagementRoute.postAckTierStart,
        body: {
          'server_url': serverUrl,
          if (authKey.isNotEmpty) 'auth_key': authKey,
          if (trustPath.isNotEmpty) 'owner_trust_file': trustPath,
          if (trustContent != null)
            'enrollment_trust': AckTierApiLocal.validateOwnerTrust(
              trustContent,
            ),
        },
      ),
    );
  }

  Future<AckTierStatus> stop() async =>
      _status(await _transport.callManagement(ManagementRoute.postAckTierStop));

  /// Null means this backend has not been configured for center management.
  Future<List<AckTierDevice>?> devices() async {
    final data = await _transport.callManagement(
      ManagementRoute.getAckTierCenter,
    );
    return switch (data) {
      {'status': 'unconfigured'} => null,
      {'status': 'available', 'nodes': final List<Object?> nodes} =>
        List.unmodifiable(
          nodes.map((value) {
            final node = _object(value);
            return (
              id: _requiredString(node['id']),
              name: _text(node['name']),
              hostname: _text(node['hostname']),
              os: _text(node['os']),
              ipv4: _text(node['ipv4']),
              ipv6: _text(node['ipv6']),
              routes: _subnets(node['routes']),
              online: node['online'] == true,
              revoked: node['key_revoked'] == true,
              lastSeen: _date(node['last_seen']),
            );
          }),
        ),
      _ => throw _invalid,
    };
  }

  Future<List<AckTierJoinRequest>> requests() async => List.unmodifiable(
    _objects(
      await _transport.callManagement(ManagementRoute.getAckTierCenterRequests),
    ).map(
      (request) => (
        nodeKey: _requiredString(request['node_key']),
        hostname: _text(request['hostname']),
        os: _text(request['os']),
        routes: _subnets(request['routes']),
        lastSeen: _date(request['last_seen']),
      ),
    ),
  );

  Future<List<AckTierKey>> keys() async => List.unmodifiable(
    _objects(
      await _transport.callManagement(ManagementRoute.getAckTierCenterKeys),
    ).map(
      (key) => (
        id: _requiredString(key['id']),
        label: _text(key['label']),
        reusable: key['reusable'] == true,
        revoked: key['revoked'] == true,
        usedCount: _count(key['used_count']),
        expiresAt: _date(key['expires_at']),
      ),
    ),
  );

  Future<AckTierGeneratedKey> createKey({
    required String label,
    required int hours,
    required bool reusable,
  }) async {
    final data = _object(
      await _transport.callManagement(
        ManagementRoute.postAckTierCenterKeys,
        body: {'label': label, 'ttl_hours': hours, 'reusable': reusable},
      ),
    );
    return (
      id: _requiredString(data['id']),
      value: _requiredString(data['key']),
    );
  }

  Future<void> revokeKey(String id) async {
    final data = await _transport.callManagement(
      ManagementRoute.deleteAckTierCenterKey,
      path: {'id': id},
    );
    if (data case {'success': true}) return;
    throw _invalid;
  }

  static AckTierStatus _status(Object? data) {
    final result = _object(data);
    final state = switch (_requiredString(result['status'])) {
      'running' => AckTierState.running,
      'stopped' => AckTierState.stopped,
      'reconnecting' => AckTierState.reconnecting,
      'error' => AckTierState.error,
      'unsupported' => AckTierState.unsupported,
      _ => AckTierState.unknown,
    };
    return (
      state: state,
      mode: _text(result['mode']),
      interfaceName: _text(result['interface_name']),
      awaitingAuthorization: result['awaiting_authorization'] == true,
      p2p: result['decentralized'] == null
          ? null
          : _object(result['decentralized']),
      p2pSaved: result['p2p_saved'] == true,
    );
  }
}

ApiException get _invalid =>
    ApiException(strings.responseDoesNotMatchAckwrapApi);

Map<String, Object?> _object(Object? value) =>
    value is Map<String, Object?> ? value : throw _invalid;

List<Map<String, Object?>> _objects(Object? value) => switch (value) {
  null => const [],
  final List<Object?> items => List.unmodifiable(items.map(_object)),
  _ => throw _invalid,
};

String _requiredString(Object? value) =>
    value is String && value.isNotEmpty ? value : throw _invalid;

String _text(Object? value) => value is String ? value : '';

List<String> _strings(Object? value) => switch (value) {
  null => const [],
  final List<Object?> items => List.unmodifiable(items.map(_requiredString)),
  _ => throw _invalid,
};

DateTime? _date(Object? value) =>
    value is String ? DateTime.tryParse(value) : null;

int _count(Object? value) => value is int ? value : 0;
