import 'dart:convert';

import 'ackwrap_api.dart'
    show ApiException, ManagementRoute, SshHostKeyChallenge;
import 'workspace_request.dart';
import 'l10n/desktop_language.dart';

part 'ssh_host_sharing_api.dart';

enum SshAuthType {
  password('password'),
  privateKey('private_key');

  const SshAuthType(this.value);
  final String value;

  String get label => switch (this) {
    password => strings.password,
    privateKey => strings.privateKey,
  };
}

typedef SshCredential = ({
  int id,
  String name,
  SshAuthType authType,
  bool hasSecret,
  String? fingerprint,
  DateTime? updatedAt,
});

typedef SshHostKey = ({String type, String fingerprint});

class SshHost {
  const SshHost({
    required this.id,
    required this.name,
    required this.group,
    required this.host,
    required this.addressHidden,
    required this.port,
    required this.username,
    required this.credentialId,
    required this.credentialName,
    required this.entryId,
    required this.entryName,
    required this.terminalType,
    required this.enabled,
    required this.tags,
    required this.notes,
    required this.keyTrusted,
    required this.status,
    required this.latency,
    required this.viaEntry,
    required this.checkedAt,
  });

  final int id, port, credentialId, latency;
  final int? entryId;
  final String name, group, host, username, credentialName, entryName;
  final String terminalType, notes, status;
  final bool enabled, addressHidden, keyTrusted, viaEntry;
  final List<String> tags;
  final DateTime? checkedAt;

  String get address {
    if (addressHidden) return strings.addressHidden;
    return '${host.contains(':') && !host.startsWith('[') ? '[$host]' : host}:$port';
  }

  String get connectionLabel {
    if (!viaEntry) return strings.direct;
    if (entryName.isNotEmpty) return strings.nodeEntrance(entryName.toString());
    return entryId == null
        ? strings.nodeEntranceNotAvailable
        : strings.nodeEntrance2(entryId.toString());
  }
}

class SshHostsApi {
  const SshHostsApi(this._request);

  final WorkspaceRequest _request;
  static ApiException get _invalid =>
      ApiException(strings.sshManagementResponseFormatNotSupported);

  Future<List<SshHost>> listHosts() async {
    final data = await _call(ManagementRoute.getAdvancedSshHosts);
    if (data is! List<Object?>) throw _invalid;
    return List.unmodifiable(data.map(_host));
  }

  Future<SshHost> getHost(int id) async {
    final host = _host(
      await _call(ManagementRoute.getAdvancedSshHostsById, id: id),
    );
    if (host.id != id) throw _invalid;
    return host;
  }

  Future<List<SshCredential>> listCredentials() async {
    final data = await _call(ManagementRoute.getAdvancedSshCredentials);
    if (data is! List<Object?>) throw _invalid;
    return List.unmodifiable(data.map(_credential));
  }

  Future<String> revealCredentialPassword(int id) async {
    final data = await _call(
      ManagementRoute.postAdvancedSshCredentialsByIdRevealPassword,
      id: id,
    );
    if (data case {'password': final String password}) return password;
    throw _invalid;
  }

  Future<SshHost> saveHost({
    int? id,
    required Map<String, Object?> body,
  }) async {
    final route = id == null
        ? ManagementRoute.postAdvancedSshHosts
        : ManagementRoute.putAdvancedSshHostsById;
    final item = _host(await _call(route, id: id, body: body));
    if (id != null && item.id != id) throw _invalid;
    return item;
  }

  Future<SshCredential> saveCredential({
    int? id,
    required String name,
    required SshAuthType authType,
    required String secret,
    required String passphrase,
  }) async {
    final route = id == null
        ? ManagementRoute.postAdvancedSshCredentials
        : ManagementRoute.putAdvancedSshCredentialsById;
    final item = _credential(
      await _call(
        route,
        id: id,
        body: {
          'name': name,
          'auth_type': authType.value,
          'secret': secret,
          'passphrase': authType == SshAuthType.privateKey ? passphrase : '',
        },
      ),
    );
    if (id != null && item.id != id) throw _invalid;
    return item;
  }

  Future<void> removeHost(int id) =>
      _action(ManagementRoute.deleteAdvancedSshHostsById, id);

  Future<void> removeCredential(int id) =>
      _action(ManagementRoute.deleteAdvancedSshCredentialsById, id);

  Future<int> testHost(int id) async {
    final data = await _call(
      ManagementRoute.postAdvancedSshHostsByIdTest,
      id: id,
    );
    if (data case {
      'success': true,
      'latency_ms': final int latency,
    } when latency >= 0) {
      return latency;
    }
    throw _invalid;
  }

  Future<SshHostKey> hostKey(int id) async => _hostKey(
    await _call(ManagementRoute.getAdvancedSshHostsByIdHostKey, id: id),
    id,
  );

  Future<void> trustHostKey(int id, SshHostKeyChallenge challenge) async {
    if (!challenge.expiresAt.isAfter(DateTime.now())) {
      throw ApiException(strings.hostFingerprintConfirmedExpiredAndRe);
    }
    final route = challenge.rotate
        ? ManagementRoute.postAdvancedSshHostsByIdHostKeyRotate
        : ManagementRoute.postAdvancedSshHostsByIdHostKeyTrust;
    final key = _hostKey(
      await _call(
        route,
        id: id,
        body: {
          'challenge_id': challenge.id,
          'fingerprint_sha256': challenge.fingerprint,
        },
      ),
      id,
    );
    if (key.fingerprint != challenge.fingerprint) throw _invalid;
  }

  Future<void> removeHostKey(int id) =>
      _action(ManagementRoute.deleteAdvancedSshHostsByIdHostKey, id);

  Future<bool> getHideAddress() async =>
      _hideAddress(await _call(ManagementRoute.getAdvancedSshSettings));

  Future<bool> setHideAddress(bool hide) async => _hideAddress(
    await _call(
      ManagementRoute.putAdvancedSshSettings,
      body: {'hide_host_address': hide},
    ),
  );

  Future<void> _action(ManagementRoute route, int id) async {
    if (await _call(route, id: id) case {'success': true}) return;
    throw _invalid;
  }

  Future<Object?> _call(
    ManagementRoute route, {
    int? id,
    Map<String, Object?>? body,
  }) => _request(route.method, route.bind({'id': ?id}), body: body);

  static bool _hideAddress(Object? data) {
    if (data case {'hide_host_address': final bool hide}) return hide;
    throw _invalid;
  }

  static SshCredential _credential(Object? data) {
    if (data case {
      'id': final int id,
      'name': final String name,
      'auth_type': final String auth,
      'has_secret': final bool hasSecret,
    } when id > 0 && (auth == 'password' || auth == 'private_key')) {
      return (
        id: id,
        name: name,
        authType: auth == 'password'
            ? SshAuthType.password
            : SshAuthType.privateKey,
        hasSecret: hasSecret,
        fingerprint: _optionalText(data['key_fingerprint']),
        updatedAt: _date(data['updated_at']),
      );
    }
    throw _invalid;
  }

  static SshHost _host(Object? data) {
    if (data
        case {
          'id': final int id,
          'name': final String name,
          'group_name': final String group,
          'host': final String host,
          'port': final int port,
          'username': final String username,
          'credential_id': final int credentialId,
          'credential_name': final String credentialName,
          'connection_mode': final String mode,
          'terminal_type': final String terminalType,
          'enabled': final bool enabled,
          'notes': final String notes,
          'host_key_status': final String trust,
          'last_status': final String status,
          'last_latency_ms': final int latency,
        }
        when id > 0 &&
            credentialId > 0 &&
            port >= 1 &&
            port <= 65535 &&
            (mode == 'direct' || mode == 'node_exposure')) {
      final rawTags = data['tags'];
      if (rawTags != null &&
          (rawTags is! List<Object?> || rawTags.any((tag) => tag is! String))) {
        throw _invalid;
      }
      return SshHost(
        id: id,
        name: name,
        group: group,
        host: data['host_hidden'] == true ? '' : host,
        addressHidden: data['host_hidden'] == true,
        port: port,
        username: username,
        credentialId: credentialId,
        credentialName: credentialName,
        entryId: switch (data['node_exposure_id']) {
          final int value when value > 0 => value,
          _ => null,
        },
        entryName: _optionalText(data['node_exposure_name']) ?? '',
        terminalType: terminalType,
        enabled: enabled,
        tags: rawTags is List<Object?>
            ? List.unmodifiable(rawTags.cast<String>())
            : const [],
        notes: notes,
        keyTrusted: trust == 'trusted',
        status: status,
        latency: latency,
        viaEntry: mode == 'node_exposure',
        checkedAt: _date(data['last_checked_at']),
      );
    }
    throw _invalid;
  }

  static final _fingerprint = RegExp(r'^SHA256:[a-zA-Z0-9+/]{43}$');
  static final _keyType = RegExp(r'^[a-zA-Z0-9@._+-]{1,128}$');

  static SshHostKey _hostKey(Object? data, int id) {
    if (data
        case {
          'host_id': final int hostId,
          'key_type': final String type,
          'fingerprint_sha256': final String fingerprint,
        }
        when hostId == id &&
            _keyType.hasMatch(type) &&
            _fingerprint.hasMatch(fingerprint)) {
      return (type: type, fingerprint: fingerprint);
    }
    throw _invalid;
  }

  static String? _optionalText(Object? value) => value is String ? value : null;

  static DateTime? _date(Object? value) => switch (value) {
    final int ms when ms > 0 && ms <= 8640000000000000 =>
      DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
    _ => null,
  };
}
