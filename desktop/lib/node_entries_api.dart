import 'ackwrap_api.dart' show ApiException, ManagementRoute;
import 'library_label.dart';
import 'workspace_request.dart';
import 'l10n/desktop_language.dart';

typedef NodeEntryTarget = ({
  int subscriptionId,
  String uid,
  String name,
  String protocol,
  String source,
});

class NodeEntry {
  const NodeEntry({
    required this.id,
    required this.name,
    required this.target,
    required this.inboundType,
    required this.listen,
    required this.port,
    required this.username,
    required this.hasPassword,
    required this.enabled,
    required this.nodeExists,
    required this.nodeEnabled,
  });

  final int id, port;
  final String name, inboundType, listen, username;
  final NodeEntryTarget target;
  final bool hasPassword, enabled, nodeExists, nodeEnabled;

  bool get targetAvailable => nodeExists && nodeEnabled;

  String get address => '${listen.contains(':') ? '[$listen]' : listen}:$port';
}

class NodeEntriesApi {
  const NodeEntriesApi(this._request);

  final WorkspaceRequest _request;
  static ApiException get _invalid =>
      ApiException(strings.nodeEntranceResponseFormatNotSupported);

  Future<List<NodeEntry>> list() async {
    final data = await _call(ManagementRoute.getAdvancedNodeExposures);
    if (data is! List<Object?>) throw _invalid;
    return List.unmodifiable(data.map(_entry));
  }

  Future<NodeEntry> save({
    int? id,
    required String name,
    required NodeEntryTarget target,
    required String listen,
    required int port,
    required String username,
    required String password,
    required bool clearPassword,
    required bool enabled,
  }) async {
    final route = id == null
        ? ManagementRoute.postAdvancedNodeExposures
        : ManagementRoute.putAdvancedNodeExposuresById;
    final entry = _entry(
      await _call(
        route,
        id: id,
        body: {
          'name': name,
          'subscription_id': target.subscriptionId,
          'node_uid': target.uid,
          'inbound_type': 'mixed',
          'listen': listen,
          'listen_port': port,
          'username': username,
          if (password.isNotEmpty) 'password': password,
          if (clearPassword) 'clear_password': true,
          'enabled': enabled,
        },
      ),
    );
    if (id != null && entry.id != id) throw _invalid;
    return entry;
  }

  Future<void> remove(int id) async {
    final data = await _call(
      ManagementRoute.deleteAdvancedNodeExposuresById,
      id: id,
    );
    if (data case {'success': true}) return;
    throw _invalid;
  }

  Future<String> share(int id) async {
    final data = await _call(
      ManagementRoute.getAdvancedNodeExposuresByIdShare,
      id: id,
    );
    if (data case {'uri': final String value} when value.length <= 4096) {
      final uri = Uri.tryParse(value);
      if (uri != null &&
          const {'socks5', 'http'}.contains(uri.scheme) &&
          uri.host.isNotEmpty &&
          uri.port > 0 &&
          uri.port <= 65535) {
        return value;
      }
    }
    throw _invalid;
  }

  Future<Object?> _call(
    ManagementRoute route, {
    int? id,
    Map<String, Object?>? body,
  }) => _request(route.method, route.bind({'id': ?id}), body: body);

  static NodeEntry _entry(Object? data) {
    if (data
        case {
          'id': final int id,
          'name': final String name,
          'subscription_id': final int subscriptionId,
          'node_uid': final String uid,
          'inbound_type': final String type,
          'listen': final String listen,
          'listen_port': final int port,
          'username': final String username,
          'has_password': final bool hasPassword,
          'enabled': final bool enabled,
          'node_exists': final bool nodeExists,
          'node_enabled': final bool nodeEnabled,
          'node_name': final String nodeName,
          'node_type': final String protocol,
          'subscription_name': final String source,
        }
        when id > 0 &&
            subscriptionId > 0 &&
            uid.isNotEmpty &&
            port >= 1 &&
            port <= 65535) {
      return NodeEntry(
        id: id,
        name: name,
        target: (
          subscriptionId: subscriptionId,
          uid: uid,
          name: libraryDisplayLabel(
            nodeName,
            nodeExists ? strings.unnamedNode : strings.nodeNoLongerExists,
          ),
          protocol: libraryDisplayLabel(protocol, ''),
          source: libraryDisplayLabel(
            source,
            strings.subscriptions2(subscriptionId.toString()),
          ),
        ),
        inboundType: type,
        listen: listen,
        port: port,
        username: username,
        hasPassword: hasPassword,
        enabled: enabled,
        nodeExists: nodeExists,
        nodeEnabled: nodeEnabled,
      );
    }
    throw _invalid;
  }
}
