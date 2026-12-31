import 'dart:io';

import 'library_label.dart';
import 'library_node_actions.dart';
import 'workspace_request.dart';
import 'l10n/desktop_language.dart';

typedef NodeGeoOption = ({String key, String label, bool preferred});
typedef NodeGeo = ({
  String asn,
  String whois,
  String owner,
  String location,
  String prefix,
  String source,
  num? lat,
  num? lng,
});
typedef NodeExitResult = ({
  String nodeIp,
  String exitIp,
  bool matched,
  String resolution,
  NodeGeo? geo,
  bool geoFailed,
});
typedef NodeTraceHop = ({
  int ttl,
  String ip,
  String hostname,
  num? rtt,
  NodeGeo? geo,
});

enum NodeTracePhase { started, hop, completed, failed, canceled }

enum NodeTraceFailure { icmpPermission, resolution, other }

class NodeTraceEvent {
  const NodeTraceEvent._({
    required this.id,
    required this.uid,
    required this.phase,
    required this.targetIp,
    required this.duration,
    required this.reached,
    this.failure,
    this.hop,
  });
  final String id, uid, targetIp;
  final NodeTracePhase phase;
  final int duration;
  final bool reached;
  final NodeTraceFailure? failure;
  final NodeTraceHop? hop;

  static NodeTraceEvent? decode(Object? data) {
    if (data
        case {
          'trace_id': final String id,
          'uid': final String uid,
          'status': final String status,
        }
        when NodeInspectionsApi.validTraceId(id) &&
            LibraryNodeActions.supportsUid(uid)) {
      final phase = NodeTracePhase.values.asNameMap()[status];
      if (phase == null) return null;
      final hop = _decodeHop(data['hop']);
      if (phase == NodeTracePhase.hop && hop == null) return null;
      return NodeTraceEvent._(
        id: id,
        uid: uid,
        phase: phase,
        // The raw node address / server name is never read from the trace frame.
        targetIp: _ip(data['resolved_ip']),
        duration: switch (data['duration_ms']) {
          final int value when value >= 0 => value,
          _ => 0,
        },
        reached: data['reached'] == true,
        failure: phase == NodeTracePhase.failed
            ? _failure(data['error'])
            : null,
        hop: hop,
      );
    }
    return null;
  }

  // Backend errors may contain private addresses. Keep only the category.
  static NodeTraceFailure _failure(Object? error) {
    if (error is! String) return NodeTraceFailure.other;
    final message = error.toLowerCase();
    if (message.startsWith('open icmp socket:') &&
        (message.contains('operation not permitted') ||
            message.contains('permission denied'))) {
      return NodeTraceFailure.icmpPermission;
    }
    if (message.startsWith('resolve trace target with alidns doh:') ||
        message.startsWith('alidns doh returned ')) {
      return NodeTraceFailure.resolution;
    }
    return NodeTraceFailure.other;
  }

  static NodeTraceHop? _decodeHop(Object? data) {
    if (data case {
      'ttl': final int ttl,
      'attempts': final List<Object?> attempts,
    } when ttl >= 1 && ttl <= 255) {
      for (final attempt in attempts) {
        if (attempt case {
          'success': true,
          'ip': final String ip,
          'rtt_ms': final num rtt,
        } when _ip(ip).isNotEmpty && rtt.isFinite && rtt >= 0) {
          final name = attempt['hostname'];
          final label = name is String && _host.hasMatch(name) ? name : '';
          return (
            ttl: ttl,
            ip: ip,
            hostname: label,
            rtt: rtt,
            geo: _geo(attempt['geo']),
          );
        }
      }
      return (ttl: ttl, ip: '', hostname: '', rtt: null, geo: null);
    }
    return null;
  }
}

class NodeInspectionsApi {
  NodeInspectionsApi(this._request);
  final WorkspaceRequest _request;

  static const geoDisabled = 'disable-geoip';
  static FormatException get _invalid =>
      FormatException(strings.nodeDiagnosticResponseFormatWasWrong);
  static final _traceId = RegExp(r'^[A-Za-z0-9-]{8,64}$');
  static final _providerId = RegExp(r'^[a-zA-Z0-9_-]{1,96}$');
  static final _shareScheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://\S+$');
  static bool validTraceId(String id) => _traceId.hasMatch(id);

  /// Caller passes this credential directly to the clipboard. Never display,
  /// persist, interpolate into errors, or pass it to diagnostics.
  Future<String> share(int id) async {
    if (id <= 0) throw _invalid;
    final data = await _request('GET', ['nodes', '$id', 'share']);
    if (data case {'uri': final String uri}
        when uri.length <= 32768 &&
            _shareScheme.hasMatch(uri) &&
            !uri.contains(RegExp(r'[\x00-\x20\x7f]')) &&
            !uri.startsWith(RegExp(r'^https?://', caseSensitive: false))) {
      return uri;
    }
    throw _invalid;
  }

  Future<List<NodeGeoOption>> geoOptions() async {
    final data = await _request('GET', ['settings', 'geoip-providers']);
    if (data case {'items': final List<Object?> items}) {
      final keys = {geoDisabled};
      return List.unmodifiable([
        for (final item in items)
          if (item case {
            'enabled': true,
            'key': final String key,
            'name': final String name,
          } when _providerId.hasMatch(key) && keys.add(key))
            (
              key: key,
              label: libraryDisplayLabel(name, strings.geoServices),
              preferred: item['is_default'] == true,
            ),
      ]);
    }
    throw _invalid;
  }

  Future<NodeExitResult> exitIp(
    String uid, {
    String provider = geoDisabled,
  }) async {
    _check(uid, provider);
    final data = await _request(
      'POST',
      ['nodes', uid, 'exit-ip'],
      query: {'geo_provider': provider},
    );
    if (data
        case {
          'uid': final String responseUid,
          'node_ip': final String nodeIp,
          'exit_ip': final String exitIp,
          'matched': final bool matched,
        }
        when responseUid == uid &&
            _ip(nodeIp).isNotEmpty &&
            _ip(exitIp).isNotEmpty) {
      return (
        nodeIp: nodeIp,
        exitIp: exitIp,
        matched: matched,
        resolution: data['resolution'] == 'alidns_doh'
            ? 'AliDNS DoH'
            : strings.ipLiterally,
        geo: _geo(data['geo']),
        geoFailed: data['geo_error'] is String && data['geo_error'] != '',
      );
    }
    throw _invalid;
  }

  Future<void> startTrace(String uid, String id, String provider) async {
    _check(uid, provider);
    if (!validTraceId(id)) throw _invalid;
    final data = await _request(
      'POST',
      ['nodes', uid, 'traceroute'],
      body: {'trace_id': id, 'geo_provider': provider},
    );
    if (data case {
      'trace_id': final String actual,
      'uid': final String target,
      'status': 'started',
    } when actual == id && target == uid) {
      return;
    }
    throw _invalid;
  }

  Future<void> cancelTrace(String uid, String id) async {
    if (!LibraryNodeActions.supportsUid(uid) || !validTraceId(id)) {
      throw _invalid;
    }
    if (await _request('DELETE', ['nodes', uid, 'traceroute', id]) case {
      'success': true,
    }) {
      return;
    }
    throw _invalid;
  }

  static void _check(String uid, String provider) {
    if (!LibraryNodeActions.supportsUid(uid) ||
        !_providerId.hasMatch(provider)) {
      throw _invalid;
    }
  }
}

final _host = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]{0,252}$');

// Only the diagnostics view needs the host. Never display a connection URI
// or other credentials a malformed node might have in its server field.
String nodeTraceHost(Object? value) {
  if (value is! String) return '';
  final host = value.trim();
  return _host.hasMatch(host) ? host : _ip(host);
}

String _ip(Object? value) =>
    value is String &&
        value.length <= 64 &&
        InternetAddress.tryParse(value) != null
    ? value
    : '';

NodeGeo? _geo(Object? data) {
  if (data is! Map<String, Object?>) return null;
  String text(String name) => switch (data[name]) {
    final String value => libraryDisplayLabel(value, ''),
    _ => '',
  };
  num? number(String name, int limit) => switch (data[name]) {
    final num value when value.isFinite && value.abs() <= limit => value,
    _ => null,
  };
  final owner = [
    text('owner'),
    text('isp'),
  ].firstWhere((v) => v.isNotEmpty, orElse: () => '');
  final asn = text('asnumber');
  final whois = text('whois');
  final location = [
    'country',
    'prov',
    'city',
    'district',
  ].map(text).where((v) => v.isNotEmpty).join(' · ');
  final source = text('source');
  final rawPrefix = data['prefix'];
  final prefix =
      rawPrefix is String &&
          RegExp(r'^[0-9a-fA-F.:]+/[0-9]{1,3}$').hasMatch(rawPrefix)
      ? rawPrefix
      : '';
  if ([owner, asn, whois, location, source, prefix].every((v) => v.isEmpty)) {
    return null;
  }
  return (
    asn: asn,
    whois: whois,
    location: location,
    owner: owner,
    prefix: prefix,
    source: source,
    lat: number('lat', 90),
    lng: number('lng', 180),
  );
}
