import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'library_label.dart' show libraryDisplayLabel;
import 'management_api.dart';
import 'management_routes.dart';
import 'node_inspections_api.dart';
import 'workspace_request.dart';
import 'l10n/desktop_language.dart';

export 'management_routes.dart';

part 'ackwrap_advanced_errors.dart';
part 'ackwrap_config_errors.dart';
part 'ackwrap_management_routes.dart';

enum CoreAction { start, stop, reload, restart }

enum LogSource { core, app }

class RuntimeInfo {
  const RuntimeInfo({
    required this.status,
    required this.version,
    required this.coreMode,
    required this.platform,
    this.proxyPort,
    this.uptimeSeconds,
    this.coreUptimeSeconds,
  });

  final String status;
  final String version;
  final String coreMode;
  final String platform;
  final int? proxyPort;
  final int? uptimeSeconds;
  final int? coreUptimeSeconds;

  bool get isRunning => status == 'running';
}

class ConfigInfo {
  const ConfigInfo({required this.hasConfig, this.fileName});

  final bool hasConfig;
  final String? fileName;
}

class ProxyMemberDetail {
  const ProxyMemberDetail({
    required this.name,
    required this.type,
    this.udp = false,
    this.delayMs,
    this.resolvedName,
    this.isGroup = false,
  });

  final String name;
  final String type;
  final bool udp;
  final int? delayMs;
  final String? resolvedName;
  final bool isGroup;

  bool get isBuiltin => _builtinProxyNames.contains(name.trim().toLowerCase());

  String get protocolLabel {
    final raw = type.trim().toLowerCase();
    if (raw.isEmpty) {
      return isBuiltin ? name.trim().toLowerCase() : 'proxy';
    }
    final normalized = switch (raw) {
      'shadowsocks' => 'ss',
      'shadowsocksr' => 'ssr',
      'hysteria' => 'hy',
      'hysteria2' => 'hy2',
      'wireguard' => 'wg',
      'loadbalance' => 'lb',
      _ => raw,
    };
    if (isGroup || raw == 'direct' || raw == 'reject' || raw == 'block') {
      return normalized;
    }
    return udp ? '$normalized / udp' : normalized;
  }

  ProxyMemberDetail copyWith({int? delayMs, bool clearDelay = false}) =>
      ProxyMemberDetail(
        name: name,
        type: type,
        udp: udp,
        delayMs: clearDelay ? null : (delayMs ?? this.delayMs),
        resolvedName: resolvedName,
        isGroup: isGroup,
      );
}

const _builtinProxyNames = {
  'direct',
  'block',
  'reject',
  'rejectdrop',
  'pass',
  'compatible',
};

class ProxyGroup {
  const ProxyGroup({
    required this.name,
    required this.type,
    required this.members,
    this.selected,
    this.udp = false,
    this.delayMs,
    this.resolvedSelected,
    this.memberDetails = const {},
  });

  final String name;
  final String type;
  final List<String> members;
  final String? selected;
  final bool udp;
  final int? delayMs;
  final String? resolvedSelected;
  final Map<String, ProxyMemberDetail> memberDetails;

  bool get isSelectable => type.toLowerCase() == 'selector';

  bool get isPolicyGroup {
    if (name == 'GLOBAL' || members.isEmpty) return true;
    for (final member in members) {
      if (_builtinProxyNames.contains(member.trim().toLowerCase())) {
        return true;
      }
      if (memberDetails[member]?.isGroup == true) return true;
    }
    return false;
  }

  int get availableCount {
    var count = 0;
    for (final member in members) {
      final detail = memberDetails[member];
      if ((detail?.delayMs ?? 0) > 0 ||
          _builtinProxyNames.contains(member.trim().toLowerCase())) {
        count++;
      }
    }
    return count;
  }

  ProxyGroup copyWith({
    String? selected,
    int? delayMs,
    bool clearDelay = false,
    String? resolvedSelected,
    Map<String, ProxyMemberDetail>? memberDetails,
  }) => ProxyGroup(
    name: name,
    type: type,
    members: members,
    selected: selected ?? this.selected,
    udp: udp,
    delayMs: clearDelay ? null : (delayMs ?? this.delayMs),
    resolvedSelected: resolvedSelected ?? this.resolvedSelected,
    memberDetails: memberDetails ?? this.memberDetails,
  );
}

class LogEntry {
  const LogEntry({
    required this.id,
    required this.time,
    required this.level,
    required this.message,
    this.tag,
  });

  final int id;
  final DateTime time;
  final String level;
  final String message;
  final String? tag;
}

class RealtimeEvent {
  const RealtimeEvent({
    required this.type,
    this.log,
    this.trace,
    this.reconcile,
    this.subscriptionStatus,
    this.runtimeStatus,
    this.geoSync,
    this.geoSyncFailures,
    this.aiAlertId,
  });

  final String type;
  final LogEntry? log;
  final NodeTraceEvent? trace;
  final Map<String, dynamic>? reconcile;
  final String? subscriptionStatus;
  final String? runtimeStatus;
  final ({int id, String status, double progress})? geoSync;
  final int? geoSyncFailures;
  final String? aiAlertId;
}

abstract interface class DesktopApi {
  Future<RuntimeInfo> getRuntime();
  Future<ConfigInfo> getConfig();
  Future<void> runCoreAction(CoreAction action);
  Future<List<ProxyGroup>> getGroups();
  Future<void> selectProxy(String group, String member);
  Future<int> testProxyDelay(String name, {int timeoutMs = 5000});
  Future<Map<String, int>> testGroupDelay(String group, {int timeoutMs = 6000});
  Future<List<LogEntry>> getLogs(LogSource source, {int limit = 200});
  Future<void> clearLogs(LogSource source);
  /// Omit [logSource] for both logs. A callback returning null skips log
  /// payloads while continuing to receive state changes on the same socket.
  Stream<RealtimeEvent> events({LogSource? Function()? logSource});
  void close();
}

class ApiException implements Exception {
  const ApiException(this.message, {this.statusCode, this.code});

  final String message;
  final int? statusCode;
  final String? code;

  @override
  String toString() => message;
}

class ManagedServiceUnavailable extends ApiException {
  ManagedServiceUnavailable() : super(strings.managedServiceUnavailable);
}

typedef ManagedServiceDetails = ({int port, String token});

class _ApiUnavailable extends ApiException {
  _ApiUnavailable() : super(strings.localAckwrapApiUnavailable);
}

class _ApiTimeout extends ApiException {
  _ApiTimeout() : super(strings.ackwrapApiRequestsTimeout);
}

class _InvalidApiResponse extends ApiException {
  _InvalidApiResponse() : super(strings.responseDoesNotMatchAckwrapApi);
}

bool isConfigCidr(String value, {required bool ipv6}) {
  if (value.length > 49) return false;
  if (value.split('/') case [final address, final prefix]
      when RegExp(r'^[a-fA-F0-9.:]+$').hasMatch(address) &&
          RegExp(r'^[0-9]{1,3}$').hasMatch(prefix)) {
    final ip = InternetAddress.tryParse(address);
    final type = ipv6 ? InternetAddressType.IPv6 : InternetAddressType.IPv4;
    if (ip?.type != type) return false;
    return int.parse(prefix) <= (ipv6 ? 128 : 32);
  }
  return false;
}

class AckwrapApi
    implements
        DesktopApi,
        DashboardApi,
        LibraryApi,
        DesktopConfigApi,
        WorkspaceTransport {
  AckwrapApi({required Uri baseUri, String? token})
    : _resolvedBaseUri = parseBaseUri(baseUri.toString()),
      _readManagedConnection = null,
      _managedSocketPath = null,
      _explicitToken = _parseToken(token);

  AckwrapApi.managed({
    required Future<ManagedServiceDetails?> Function() readConnection,
    String? token,
    String? socketPath,
  }) : _readManagedConnection = readConnection,
       _managedSocketPath = socketPath,
       _explicitToken = _parseToken(token);

  static const _requestTimeout = Duration(seconds: 8);
  // Reload can use the 60-second readiness budget for both the new core and
  // a rollback, in addition to stopping the previous instance.
  static const _coreActionTimeout = Duration(seconds: 150);
  static const _configValidationTimeout = Duration(seconds: 60);
  static const _nodeProbeTimeout = Duration(seconds: 30);
  // The backend's explicit release check has a 60-second GitHub budget.
  static const _appReleaseCheckTimeout = Duration(seconds: 65);
  // The backend prepares GeoIP and GeoSite serially and may also fetch both
  // fallback databases. Each download can try two 30-second requests.
  static const _geoSourceSwitchTimeout = Duration(minutes: 5);
  static const _maxRequestBytes = 2 * 1024 * 1024;
  static const _maxResponseBytes = 2 * 1024 * 1024;
  static const _maxRealtimeChars = 1024 * 1024;
  static const _maxTrafficChars = 1024;
  static const _maxLogEntries = 1000;
  static const _maxDateMilliseconds = 8640000000000000;
  static const _proxyModes = {'rule', 'global', 'direct'};
  static const _inboundModes = {'tun', 'mixed', 'tun_mixed'};
  static const _runtimeStates = {
    'running',
    'stopped',
    'no_config',
    'not_installed',
    'error',
  };

  static ApiException get _invalidBase =>
      ApiException(strings.enterHttpRingbackAddressEG);
  static ApiException get _invalidResponse => _InvalidApiResponse();
  static ApiException get _transportError => _ApiUnavailable();
  static ApiException get _closedClient =>
      ApiException(strings.ackwrapApiClientClosed);
  static ApiException get _requestTooLarge =>
      ApiException(strings.ackwrapApiRequestTooBig);
  static ApiException get _manualSubscription =>
      ApiException(strings.localManualImportSourceCannotBe);
  static const _manualSubscriptionUrl = 'manual://local';

  // Check the original string as Uri.parse normalizes away some forbidden
  // inputs, such as dot segments or empty user info.
  static final _basePattern = RegExp(
    r'^http://(?:localhost|(?:[0-9]{1,3}\.){3}[0-9]{1,3}|\[[0-9a-f:.]+\])'
    r'(?::[0-9]{1,5})?/?$',
    caseSensitive: false,
  );
  static final _tokenPattern = RegExp(r'^[!-~]+$');
  // Start only at the beginning of a URL scheme candidate; otherwise a long
  // dotted word can make the regex rescan the same suffix many times.
  static final _logUrl = RegExp(
    r'''(?<![a-z0-9+.-])[a-z0-9+.-]+://[^\s"'<>]+''',
    caseSensitive: false,
  );
  static final _logAuth = RegExp(
    r'''(\b(?:Bearer|Basic)[ \t]+)[^\s"'<>]+''',
    caseSensitive: false,
  );
  static final _logCredential = RegExp(
    r'''\b((?:access[_-]?token|(?:ackwrap[_-]?)?api[_-]?(?:token|key)|token|'''
    r'''secret|password|passwd|private[_-]?key|psk|uuid)["']?\s*[:=]\s*)'''
    r'''(?:"(?:[^"\\]|\\[\s\S])*(?:"|$)|'(?:[^'\\]|\\[\s\S])*(?:'|$)|[^\s"'&,;<>]+)''',
    caseSensitive: false,
  );
  static final _subscriptionScheme = RegExp(
    r'^https?://',
    caseSensitive: false,
  );
  static final _urlWhitespace = RegExp(r'[\x00-\x20\x7f]');
  static final _invalidNodeUidChars = RegExp(r'[/\\\x00-\x1f\x7f-\x9f]');
  static final _nodeProtocolLabel = RegExp(r'^[a-zA-Z0-9_-]{1,32}$');
  static final _invalidFileNameChars = RegExp(
    r'[<>:"/\\|?*\x00-\x1f\x7f-\x9f]',
  );
  static final _reservedFileStem = RegExp(
    r'^(CON|PRN|AUX|NUL|(COM|LPT)[1-9])$',
  );

  Uri? _resolvedBaseUri;
  final Future<ManagedServiceDetails?> Function()? _readManagedConnection;
  final String? _managedSocketPath;
  final String? _explicitToken;
  String? _managedToken;
  String? get _token => _explicitToken ?? _managedToken;
  final _clients = <HttpClient>{};
  final _sockets = <WebSocket>{};
  bool _closed = false;

  /// Managed windows rediscover the service instead of inheriting its address
  /// or generated token. A null address identifies the managed connection.
  Future<void> handOffSshWorkbench(
    Future<void> Function(Uri?, String?) open,
  ) async {
    if (_closed) throw _closedClient;
    return open(
      _readManagedConnection == null ? _resolvedBaseUri : null,
      _explicitToken,
    );
  }

  Uri? get resolvedEndpoint => _resolvedBaseUri;

  Future<({Uri uri, String? token})> _resolveConnection() async {
    if (_closed) throw _closedClient;
    final readConnection = _readManagedConnection;
    if (readConnection == null) {
      return (uri: _resolvedBaseUri!, token: _explicitToken);
    }
    ManagedServiceDetails? connection;
    try {
      connection = await readConnection();
    } catch (_) {
      // Only report the local failure, never native data or credentials.
    }
    if (_closed) throw _closedClient;
    if (connection == null ||
        connection.port < 1 ||
        connection.port > 65535 ||
        !_tokenPattern.hasMatch(connection.token)) {
      _resolvedBaseUri = null;
      _managedToken = null;
      throw ManagedServiceUnavailable();
    }
    final address = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: connection.port,
    );
    _resolvedBaseUri = address;
    _managedToken = connection.token;
    return (uri: address, token: _explicitToken ?? connection.token);
  }

  /// Accepts only HTTP on numeric IPv4 (127/8) or IPv6 (::1) loopback.
  /// `localhost` is rewritten to `127.0.0.1` without a DNS lookup.
  /// Only an optional port and a single trailing slash are allowed.
  static Uri parseBaseUri(String value) {
    final input = value.trim();
    if (!_basePattern.hasMatch(input)) throw _invalidBase;
    try {
      final uri = Uri.parse(input);
      final address = uri.host == 'localhost'
          ? InternetAddress.loopbackIPv4
          : InternetAddress.tryParse(uri.host);
      if (address == null ||
          !address.isLoopback ||
          uri.port < 1 ||
          uri.port > 65535) {
        throw _invalidBase;
      }
      final host = address.type == InternetAddressType.IPv6
          ? InternetAddress.loopbackIPv6.address
          : address.rawAddress.join('.');
      return Uri(scheme: 'http', host: host, port: uri.port);
    } on FormatException {
      throw _invalidBase;
    }
  }

  static String? _parseToken(String? token) {
    final trimmed = token?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    if (!_tokenPattern.hasMatch(trimmed)) {
      throw ApiException(strings.apiTokenCanOnlyContainAscii);
    }
    return trimmed;
  }

  @override
  Future<RuntimeInfo> getRuntime() async {
    final data = await _request('GET', ['runtime']);
    if (data case {
      'core_mode': 'embedded',
      'status': final String status,
      'platform': final String platform,
    } when _runtimeStates.contains(status) && platform.trim().isNotEmpty) {
      final version = data['version'];
      final port = data['proxy_port'];
      final serviceUptime = data['uptime_seconds'];
      final uptime = data['core_uptime_seconds'];
      if ((version == null || version is String) &&
          (port == null || (port is int && port > 0 && port <= 65535)) &&
          (uptime == null || (uptime is int && uptime >= 0))) {
        return RuntimeInfo(
          status: status,
          version: version as String? ?? '',
          coreMode: 'embedded',
          platform: platform,
          proxyPort: port as int?,
          uptimeSeconds: serviceUptime is int && serviceUptime >= 0
              ? serviceUptime
              : null,
          coreUptimeSeconds: uptime as int?,
        );
      }
    }
    throw _invalidResponse;
  }

  @override
  Future<ConfigInfo> getConfig() async {
    final data = await _request(
      'GET',
      ['config', 'status'],
      query: {'validate': 'false'},
    );
    if (data case {'has_config': final bool hasConfig}) {
      final fileName = data['file_name'];
      if (fileName == null || fileName is String) {
        return ConfigInfo(hasConfig: hasConfig, fileName: fileName as String?);
      }
    }
    throw _invalidResponse;
  }

  @override
  Future<void> runCoreAction(CoreAction action) async {
    final endpoint = switch (action) {
      CoreAction.start => 'start',
      CoreAction.stop => 'stop',
      CoreAction.reload => 'reload-config',
      CoreAction.restart => 'restart',
    };
    final data = await _request('POST', [
      'core',
      endpoint,
    ], timeout: _coreActionTimeout);
    if (data is! Map<String, Object?> || data['success'] != true) {
      throw ApiException(strings.ackwrapDidNotConfirmSuccessOf);
    }
  }

  static int? _latestDelay(Object? rawProxy) {
    if (rawProxy is! Map<String, Object?>) return null;
    final history = rawProxy['history'];
    if (history is! List<Object?>) return null;
    for (var i = history.length - 1; i >= 0; i--) {
      final item = history[i];
      if (item is Map<String, Object?>) {
        final delay = item['delay'];
        if (delay is int && delay > 0) return delay;
      }
    }
    return null;
  }

  static String _resolveChain(
    String name,
    Map<String, Object?> proxies, [
    Set<String>? visited,
  ]) {
    final seen = visited ?? <String>{};
    var current = name;
    while (current.isNotEmpty && seen.add(current)) {
      final entry = proxies[current];
      if (entry is! Map<String, Object?> || !entry.containsKey('all')) {
        break;
      }
      final now = entry['now'];
      if (now is! String || now.isEmpty) break;
      current = now;
    }
    return current;
  }

  static int? _resolveDelay(
    String name,
    Map<String, Object?> proxies, [
    Set<String>? visited,
  ]) {
    final seen = visited ?? <String>{};
    if (name.isEmpty || !seen.add(name)) return null;
    final entry = proxies[name];
    final direct = _latestDelay(entry);
    if (direct != null) return direct;
    if (entry is Map<String, Object?> && entry.containsKey('all')) {
      final now = entry['now'];
      if (now is String && now.isNotEmpty) {
        return _resolveDelay(now, proxies, seen);
      }
    }
    return null;
  }

  @override
  Future<List<ProxyGroup>> getGroups() async {
    final data = await _request('GET', ['clash', 'proxies']);
    if (data case {'proxies': final Map<String, Object?> proxies}) {
      final groups = <ProxyGroup>[];
      for (final MapEntry(key: name, value: proxy) in proxies.entries) {
        if (proxy is! Map<String, Object?> || !proxy.containsKey('all')) {
          continue;
        }
        final all = proxy['all'];
        final type = proxy['type'];
        final now = proxy['now'];
        if (all is! List<Object?> ||
            all.any((member) => member is! String) ||
            type is! String ||
            (now != null && now is! String)) {
          throw _invalidResponse;
        }
        final memberNames = List<String>.unmodifiable(all.cast<String>());
        final details = <String, ProxyMemberDetail>{};
        for (final memberName in memberNames) {
          final rawMember = proxies[memberName];
          final memberMap = rawMember is Map<String, Object?>
              ? rawMember
              : null;
          final memberType = memberMap?['type'] is String
              ? memberMap!['type'] as String
              : '';
          final memberUdp = memberMap?['udp'] == true;
          final isGroup = memberMap?.containsKey('all') == true;
          final resolved = isGroup
              ? _resolveChain(memberName, proxies)
              : null;
          details[memberName] = ProxyMemberDetail(
            name: memberName,
            type: memberType,
            udp: memberUdp,
            delayMs: _resolveDelay(memberName, proxies),
            resolvedName: resolved != null && resolved != memberName
                ? resolved
                : null,
            isGroup: isGroup,
          );
        }
        final selected = now is String && now.isNotEmpty ? now : null;
        final resolvedSelected = selected != null
            ? _resolveChain(selected, proxies)
            : null;
        groups.add(
          ProxyGroup(
            name: name,
            type: type,
            members: memberNames,
            selected: selected,
            udp: proxy['udp'] == true,
            delayMs: _resolveDelay(name, proxies),
            resolvedSelected:
                resolvedSelected != null && resolvedSelected != selected
                ? resolvedSelected
                : null,
            memberDetails: Map<String, ProxyMemberDetail>.unmodifiable(details),
          ),
        );
      }
      return List.unmodifiable(groups);
    }
    throw _invalidResponse;
  }

  @override
  Future<void> selectProxy(String group, String member) async {
    // Uri normalizes dot segments, so never substitute either for a name.
    if (group.isEmpty || group == '.' || group == '..' || member.isEmpty) {
      throw ApiException(strings.policyGroupOrNodeNameInvalid);
    }
    await _request(
      'PUT',
      ['clash', 'proxies', group],
      body: {'name': member},
      expectNoContent: true,
    );
  }

  @override
  Future<int> testProxyDelay(String name, {int timeoutMs = 5000}) async {
    if (name.isEmpty || name == '.' || name == '..') {
      throw ApiException(strings.policyGroupOrNodeNameInvalid);
    }
    final data = await _request(
      'GET',
      ['clash', 'proxies', name, 'delay'],
      query: {'timeout': '$timeoutMs'},
      timeout: Duration(milliseconds: timeoutMs + 5000),
    );
    if (data case {'delay': final int delay} when delay > 0) {
      return delay;
    }
    throw _invalidResponse;
  }

  @override
  Future<Map<String, int>> testGroupDelay(
    String group, {
    int timeoutMs = 6000,
  }) async {
    if (group.isEmpty || group == '.' || group == '..') {
      throw ApiException(strings.policyGroupOrNodeNameInvalid);
    }
    final data = await _request(
      'GET',
      ['clash', 'group', group, 'delay'],
      query: {'timeout': '$timeoutMs'},
      timeout: Duration(milliseconds: timeoutMs + 6000),
    );
    if (data is! Map<String, Object?>) throw _invalidResponse;
    final result = <String, int>{};
    for (final MapEntry(:key, :value) in data.entries) {
      if (value is int && value > 0) {
        result[key] = value;
      }
    }
    return Map<String, int>.unmodifiable(result);
  }

  @override
  Future<List<LogEntry>> getLogs(LogSource source, {int limit = 200}) async {
    if (limit < 1 || limit > _maxLogEntries) {
      throw ApiException(strings.numberOfLogsMustBeBetween);
    }
    final data = await _request(
      'GET',
      ['logs', if (source == LogSource.core) 'core' else 'tool'],
      query: {'limit': '$limit'},
    );
    if (data is! List<Object?>) throw _invalidResponse;
    return List.unmodifiable(data.map((entry) => _parseLog(entry, source)));
  }

  @override
  Future<void> clearLogs(LogSource source) => _action('DELETE', [
    'logs',
    if (source == LogSource.core) 'core' else 'tool',
  ]);

  @override
  Stream<RealtimeEvent> events({LogSource? Function()? logSource}) =>
      _webSocketStream(
        ['realtime', 'ws'],
        (data) => _parseEvent(data, logSource),
        pingInterval: const Duration(seconds: 20),
      );

  @override
  // The embedded Clash read handler discards incoming frames, including Ping.
  Stream<TrafficSample> traffic() => _webSocketStream(
    ['clash', 'traffic'],
    _parseTraffic,
    maxFrameChars: _maxTrafficChars,
  );

  @override
  Future<DashboardUsage> getUsage() async {
    final data = await _request('GET', ['runtime', 'summary']);
    if (data
        case {
          'monthly_traffic': {
            'upload_bytes': final int up,
            'download_bytes': final int down,
          },
          'subscription_count': final int count,
          'subscription_total_bytes': final int total,
          'traffic_reported_count': final int reported,
          'expired_subscription_count': final int expired,
        }
        when up >= 0 &&
            down >= 0 &&
            up <= 0x7FFFFFFFFFFFFFFF - down &&
            count >= 0 &&
            total >= 0 &&
            reported >= 0 &&
            reported <= count &&
            expired >= 0 &&
            expired <= count) {
      final nextExpiry = data['next_expiry'];
      final expiry = switch (nextExpiry) {
        null => null,
        {'expire_at': final int time} when time > 0 => _parseOptionalTime(time),
        _ => throw _invalidResponse,
      };
      final error = data['traffic_error'];
      return DashboardUsage(
        monthlyBytes: up + down,
        subscriptionBytes: reported == 0 && count > 0 ? null : total,
        expiredCount: expired,
        nextExpiry: expiry,
        nextExpiryName: switch (nextExpiry) {
          {'name': final String name} when expiry != null =>
            libraryDisplayLabel(name, ''),
          _ => null,
        },
        recordingError: error is String && error.isNotEmpty,
      );
    }
    throw _invalidResponse;
  }

  @override
  Future<DashboardConnections> getConnections() async {
    final data = await _request('GET', ['clash', 'connections']);
    if (data
        case {
          'uploadTotal': final int up,
          'downloadTotal': final int down,
          'connections': final Object? rows,
        }
        when up >= 0 && down >= 0 && (rows == null || rows is List<Object?>)) {
      final items = (rows as List<Object?>?) ?? const [];
      final flows = _latestFlows(items);
      final memory = data['memory'];
      return DashboardConnections(
        activeCount: items.length,
        uploadBytes: up,
        downloadBytes: down,
        memoryBytes: memory is int && memory >= 0 ? memory : null,
        flows: flows,
      );
    }
    throw _invalidResponse;
  }

  // Select before redacting and formatting labels. Equal timestamps retain
  // source order, including rows without a start time.
  List<DesktopFlow> _latestFlows(List<Object?> items) {
    final newest = SplayTreeMap<(int, int), DateTime?>((a, b) {
      final byTime = b.$1.compareTo(a.$1);
      return byTime != 0 ? byTime : a.$2.compareTo(b.$2);
    });
    for (var i = 0; i < items.length; i++) {
      final data = items[i];
      if (data
          case {
            'id': final String id,
            'metadata': Map<String, Object?>(),
            'upload': final int upload,
            'download': final int download,
          }
          when id.isNotEmpty &&
              id.length <= 128 &&
              upload >= 0 &&
              download >= 0) {
        final start = data['start'];
        final time = start is String ? DateTime.tryParse(start) : null;
        final stamp = time?.millisecondsSinceEpoch ?? 0;
        if (newest.length == DashboardConnections.flowLimit) {
          final oldest = newest.lastKey()!;
          if (stamp <= oldest.$1) continue;
          newest.remove(oldest);
        }
        newest[(stamp, i)] = time;
      }
    }
    return List.unmodifiable(
      newest.entries.map((entry) {
        final data = items[entry.key.$2] as Map;
        final metadata = data['metadata'] as Map;
        final path = metadata['processPath'];
        final process = path is String
            ? _shortFlowLabel(
                path.split(RegExp(r'[/\\]')).last.split(' (').first,
              )
            : '';
        final host = _shortFlowLabel(metadata['host']);
        final address = host.isNotEmpty
            ? host
            : _shortFlowLabel(metadata['destinationIP']);
        final portValue = metadata['destinationPort'];
        final port = switch (portValue) {
          final int number => number,
          final String text => int.tryParse(text),
          _ => null,
        };
        final target =
            address.isEmpty || port == null || port < 1 || port > 65535
            ? address
            : address.contains(':')
            ? '[$address]:$port'
            : '$address:$port';
        final chains = data['chains'];
        final destIP = _shortFlowLabel(metadata['destinationIP']);
        final srcIP = _shortFlowLabel(metadata['sourceIP']);
        return DesktopFlow(
          id: data['id'] as String,
          source: process.isNotEmpty ? process : srcIP,
          target: target,
          outbound: _shortFlowLabel(
            chains is List<Object?> ? chains.firstOrNull : null,
          ),
          uploadBytes: data['upload'] as int,
          downloadBytes: data['download'] as int,
          startedAt: entry.value,
          rule: _shortFlowLabel(data['rule']),
          host: host,
          destinationIP: destIP,
          sourceIP: srcIP,
          processName: process,
        );
      }),
    );
  }

  static final _flowControlChars = RegExp(r'[\x00-\x1f\x7f-\x9f]');

  String _shortFlowLabel(Object? value) {
    if (value is! String) return '';
    final label = _redactText(value).replaceAll(_flowControlChars, ' ').trim();
    return label.length <= 256 ? label : '${label.substring(0, 255)}…';
  }

  @override
  Future<String> getProxyMode() => _getMode('proxy-mode', _proxyModes);

  @override
  Future<String> getInboundMode() => _getMode('inbound-mode', _inboundModes);

  @override
  Future<void> setProxyMode(String mode) =>
      _setMode('proxy-mode', mode, _proxyModes);

  @override
  Future<void> setInboundMode(String mode) =>
      _setMode('inbound-mode', mode, _inboundModes);

  Future<String> _getMode(String setting, Set<String> modes) async {
    final data = await _request('GET', ['settings', setting]);
    if (data case {'mode': final String mode} when modes.contains(mode)) {
      return mode;
    }
    throw _invalidResponse;
  }

  Future<void> _setMode(String setting, String mode, Set<String> modes) async {
    if (!modes.contains(mode)) throw ApiException(strings.modeInvalid);
    try {
      await _action(
        'PUT',
        ['settings', setting],
        body: {'mode': mode},
        timeout: _configValidationTimeout,
      );
    } on ApiException catch (error) {
      if (error.statusCode != HttpStatus.conflict ||
          error.code == 'DEVICE_MODE_CONFIRMATION_REQUIRED') {
        rethrow;
      }
      throw ApiException(
        strings.stopCoreAndSwitchMode,
        statusCode: HttpStatus.conflict,
      );
    }
  }

  @override
  Future<List<DesktopSubscription>> listSubscriptions() => _readSubscriptions();

  Future<List<_SavedSubscription>> _readSubscriptions() async {
    final data = await _request('GET', ['subscriptions']);
    if (data is! List<Object?>) throw _invalidResponse;
    return List.unmodifiable(data.map(_parseSubscription));
  }

  @override
  Future<void> saveSubscription({
    DesktopSubscription? existing,
    required String name,
    String? url,
  }) async {
    if (existing?.isManual ?? false) throw _manualSubscription;
    final label = name.trim();
    if (label.isEmpty) throw ApiException(strings.enterSubscriberName);
    final inputUrl = url?.trim() ?? '';
    final replacement = inputUrl.isEmpty
        ? null
        : _validateSubscriptionUrl(inputUrl);

    if (existing == null) {
      if (replacement == null) {
        throw ApiException(strings.enterHttpOrHtpsSubscriptionAddress);
      }
      final data = await _request(
        'POST',
        ['subscriptions'],
        body: {'name': label, 'url': replacement},
      );
      if (_parseSubscription(data).isManual) throw _invalidResponse;
    } else {
      final current = await _writableSubscription(existing.id);
      final data = await _request(
        'PUT',
        ['subscriptions', '${current.id}'],
        body: {...current._settings, 'name': label, 'url': ?replacement},
      );
      final saved = _parseSubscription(data);
      if (saved.isManual || saved.id != current.id) throw _invalidResponse;
    }
  }

  @override
  Future<void> syncSubscriptions({int? id}) async {
    // The all-subscriptions operation already excludes manual imports.
    if (id != null) await _writableSubscription(id);
    await _action('POST', ['subscriptions', if (id != null) '$id', 'sync']);
  }

  @override
  Future<void> deleteSubscription(int id) async {
    await _writableSubscription(id);
    await _action('DELETE', ['subscriptions', '$id']);
  }

  @override
  Future<void> clearLocalSubscription(int id) async {
    final current = await _getSubscription(id);
    if (!current.isManual || current.nodeCount == 0) {
      throw ApiException(strings.thereNoEmptyLocalNodes);
    }
    // The manual-source DELETE clears its nodes, not the subscription row.
    await _action('DELETE', ['subscriptions', '$id']);
  }

  Future<_SavedSubscription> _writableSubscription(int id) async {
    final item = await _getSubscription(id);
    if (item.isManual) throw _manualSubscription;
    return item;
  }

  Future<_SavedSubscription> _getSubscription(int id) async {
    if (id <= 0) throw ApiException(strings.invalidSubscriptionId);
    // There is no GET by ID. Re-read before a mutation so the source and its
    // current metadata are known, rather than trusting a stale row or draft.
    for (final item in await _readSubscriptions()) {
      if (item.id == id) return item;
    }
    throw ApiException(strings.subscriptionNotFoundRefreshList);
  }

  @override
  Future<DesktopNodePage> listNodes({
    String keyword = '',
    int offset = 0,
    int limit = 50,
  }) async {
    if (offset < 0 || limit < 1 || limit > 200) {
      throw ApiException(strings.nodeBreakArgumentInvalid);
    }
    final filter = keyword.trim();
    final data = await _request(
      'GET',
      ['nodes'],
      query: {
        if (filter.isNotEmpty) 'keyword': filter,
        'offset': '$offset',
        'limit': '$limit',
      },
    );
    if (data case {
      'items': final List<Object?> items,
      'total': final int total,
    } when total >= 0 && items.length <= limit) {
      return DesktopNodePage(
        items: List.unmodifiable(items.map(_parseNode)),
        total: total,
      );
    }
    throw _invalidResponse;
  }

  @override
  Future<void> setNodeEnabled(String uid, bool value, {int? id}) =>
      _setNodeFlag(uid, 'enabled', value, id);

  @override
  Future<void> setNodePreferred(String uid, bool value, {int? id}) =>
      _setNodeFlag(uid, 'preferred', value, id);

  Future<void> _setNodeFlag(
    String uid,
    String flag,
    bool value,
    int? id,
  ) async {
    _checkNodeUid(uid);
    await _action(
      'PUT',
      ['nodes', uid, flag],
      body: {'id': ?id, 'value': value},
    );
  }

  @override
  Future<int?> testNode(String uid) async {
    _checkNodeUid(uid);
    final data = await _request(
      'POST',
      ['nodes', 'tcping'],
      body: {
        'uids': [uid],
      },
      timeout: _nodeProbeTimeout,
    );
    if (data is! List<Object?>) throw _invalidResponse;
    if (data.isEmpty) throw ApiException(strings.nodeDoesNotExistTryAgain);
    int? measured;
    // A stable UID may occur in multiple subscriptions. Accept a successful
    // measurement for that UID even if another copy did not respond.
    for (final result in data) {
      if (result case {
        'uid': final String resultUid,
        'success': final bool success,
        'latency_ms': final int latency,
      } when resultUid == uid && latency >= 0) {
        if (success) measured ??= latency;
      } else {
        throw _invalidResponse;
      }
    }
    return measured;
  }

  @override
  Future<NodeImportPreview> previewNodeImport(String content) async {
    final data = await callManagement(
      ManagementRoute.postNodesImportPreview,
      body: _nodeImportBody(content),
    );
    if (data case {
      'count': final int count,
      'items': final List<Object?> items,
    } when count == items.length) {
      final preview = <({String name, String protocol})>[];
      for (final item in items) {
        if (item case {'name': final String name, 'type': final String type}) {
          preview.add((
            name: _safeNodeName(name, item['server']),
            protocol: _nodeProtocolLabel.hasMatch(type)
                ? type
                : strings.unknown,
          ));
        } else {
          throw _invalidResponse;
        }
      }
      return NodeImportPreview(items: List.unmodifiable(preview));
    }
    throw _invalidResponse;
  }

  @override
  Future<NodeImportResult> importNodes(String content) async {
    final data = await callManagement(
      ManagementRoute.postNodesImport,
      body: _nodeImportBody(content),
    );
    if (data case {
      'imported': final int imported,
      'subscription_id': final int id,
    } when imported > 0 && id > 0) {
      return (
        imported: imported,
        subscriptionId: id,
        hasWarning: switch (data['warning']) {
          final String warning => warning.isNotEmpty,
          _ => false,
        },
      );
    }
    throw _invalidResponse;
  }

  @override
  Future<List<DesktopConfigFile>> listConfigFiles() async {
    final data = await _request(
      'GET',
      ['config', 'files'],
      query: {'validate': 'false'},
    );
    if (data is! List<Object?>) throw _invalidResponse;
    return List.unmodifiable(data.map(_parseConfigFile));
  }

  @override
  Future<void> selectConfig(String name) async {
    final fileName = _configFileName(name, normalizeExtension: false);
    final data = await _request(
      'PUT',
      ['config', 'active'],
      body: {'file_name': fileName},
      timeout: _configValidationTimeout,
    );
    if (data case {
      'file_name': final String confirmed,
      'has_config': true,
      'validated': true,
      'valid': true,
    } when confirmed == fileName) {
      return;
    }
    throw ApiException(strings.ackwrapDoesNotConfirmThatConfiguration);
  }

  Future<Map<String, Object?>> _getGenerateRequest() async {
    final defaults = await _request('GET', ['config', 'generate']);
    if (defaults case {
      'default_outbound': String(),
      'inbound_listen': String(),
      'inbound_port': final int defaultPort,
      'tun_ipv4_address': String(),
      'tun_ipv6_address': String(),
      'log_level': String(),
    } when defaultPort >= 0 && defaultPort <= 65535) {
      return defaults as Map<String, Object?>;
    }
    throw _invalidResponse;
  }

  @override
  Future<ConfigGenerationDefaults> getGenerationDefaults() async {
    final defaults = await _getGenerateRequest();
    final port = defaults['inbound_port'] as int;
    final outbound = defaults['default_outbound'] as String;
    final level = defaults['log_level'] as String;
    final ipv4 = defaults['tun_ipv4_address'] as String;
    final ipv6 = defaults['tun_ipv6_address'] as String;
    return (
      outbound: const {'direct', 'proxy'}.contains(outbound) ? outbound : null,
      mixedPort: port == 0 ? null : port,
      logLevel: configLogLevels.contains(level) ? level : null,
      tunIpv4: isConfigCidr(ipv4, ipv6: false) ? ipv4 : null,
      tunIpv6: isConfigCidr(ipv6, ipv6: true) ? ipv6 : null,
    );
  }

  @override
  Future<ConfigGenerationPreview> generateConfiguration({
    int? mixedPort,
    String? outbound,
    String? logLevel,
    String? tunIpv4,
    String? tunIpv6,
  }) async {
    if (mixedPort != null && (mixedPort < 1 || mixedPort > 65535)) {
      throw _GenerationFailure(strings.mixedPortMustBeBetween1);
    }
    if ((outbound != null && outbound != 'direct' && outbound != 'proxy') ||
        (logLevel != null && !configLogLevels.contains(logLevel)) ||
        (tunIpv4 != null && !isConfigCidr(tunIpv4, ipv6: false)) ||
        (tunIpv6 != null && !isConfigCidr(tunIpv6, ipv6: true))) {
      throw _GenerationFailure(strings.configureGenerationParametersInvalid);
    }
    final defaults = await _getGenerateRequest();
    final data = await _request(
      'POST',
      ['config', 'generate'],
      body: {
        ...defaults,
        'inbound_listen': '127.0.0.1',
        'default_outbound': ?outbound,
        'inbound_port': ?mixedPort,
        'log_level': ?logLevel,
        'tun_ipv4_address': ?tunIpv4,
        'tun_ipv6_address': ?tunIpv6,
      },
      timeout: _configValidationTimeout,
    );
    if (data case {'valid': false}) {
      throw ConfigValidationException(diagnostic: data['error']);
    }
    if (data case {
      'valid': true,
      'config': final Map<String, Object?> config,
    }) {
      return ConfigGenerationPreview(config, managementToken: _token);
    }
    throw _invalidResponse;
  }

  @override
  Future<void> saveGeneratedConfig(String name) async {
    final fileName = _configFileName(name);
    try {
      // Apply validates the candidate again before saving. It does not reload.
      await _action(
        'POST',
        ['config', 'apply'],
        body: {'file_name': fileName},
        timeout: _configValidationTimeout,
      );
    } on ApiException catch (error) {
      if (error.statusCode != HttpStatus.internalServerError &&
          error is! _InvalidApiResponse) {
        rethrow;
      }
      throw ApiException(
        strings.couldNotSaveCandidateProfileRegenerate,
        statusCode: error.statusCode,
      );
    }
  }

  @override
  Future<void> backupConfig() => _action('POST', ['config', 'backup']);

  @override
  Future<void> generateDefaultConfig() async {
    final data = await callManagement(ManagementRoute.postConfigDefault);
    if (data case {'success': true}) return;
    throw _invalidResponse;
  }

  @override
  Future<List<DesktopConfigBackup>> listConfigBackups() async {
    final data = await callManagement(ManagementRoute.getConfigBackups);
    if (data is! List<Object?>) throw _invalidResponse;
    return List.unmodifiable(data.map(_parseConfigBackup));
  }

  @override
  Future<void> restoreLatestConfigBackup() async {
    final data = await callManagement(ManagementRoute.postConfigRestore);
    if (data case {'success': true}) return;
    throw _invalidResponse;
  }

  @override
  WorkspaceRequest get workspaceRequest => _workspaceRequest;

  @override
  WorkspaceManagementCall get managementCall => callManagement;

  Future<Object?> _workspaceRequest(
    String method,
    List<String> path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) async {
    if (path.isEmpty ||
        path.any(
          (segment) => segment.isEmpty || segment == '.' || segment == '..',
        )) {
      throw ApiException(strings.interfacePathNotValid);
    }
    return _request(
      method,
      path,
      query: query,
      body: body,
      timeout: _workspaceTimeout(method, path, body),
    );
  }

  static Duration _workspaceTimeout(
    String method,
    List<String> path,
    Object? body,
  ) => switch ((method, path)) {
    ('GET', ['app', 'update']) => _appReleaseCheckTimeout,
    ('POST', ['app', 'update']) => const Duration(minutes: 15),
    // Content GET may prepare the cache; Geo lookups may resolve DNS.
    ('GET', ['rules', 'subscriptions', _, 'content']) ||
    ('GET', ['rules', 'geo', 'rule-sets', _, 'content']) ||
    ('GET', ['rules', 'geo', 'lookup']) => _configValidationTimeout,
    ('GET', ['advanced', 'ssh', 'sessions', _, ...]) =>
      _configValidationTimeout,
    // Center reads may use two consecutive upstream requests for delegation.
    ('GET', ['acktier', 'center', ...]) => const Duration(seconds: 20),
    ('GET', _) => _requestTimeout,
    ('POST', ['core', _]) => _coreActionTimeout,
    ('PUT', ['settings', 'general'])
        when body is Map && body.containsKey('geo_source') =>
      _geoSourceSwitchTimeout,
    (_, ['nodes', _, 'exit-ip']) => _nodeProbeTimeout,
    _ => _configValidationTimeout,
  };

  Stream<T> _webSocketStream<T>(
    List<String> path,
    T? Function(Object?) parse, {
    Map<String, String>? query,
    int maxFrameChars = _maxRealtimeChars,
    Duration? pingInterval,
    void Function(WebSocket)? onConnected,
  }) {
    late final StreamController<T> stream;
    HttpClient? handshake;
    WebSocket? activeSocket;
    var canceled = false;

    Future<void> connect() async {
      try {
        if (_closed) return;
        final (:uri, :token) = await _endpoint(path, query);
        if (canceled) return;
        final socket = await _withClient(_requestTimeout, (client) {
          handshake = client;
          return WebSocket.connect(
            uri.replace(scheme: 'ws').toString(),
            headers: token == null
                ? null
                : {HttpHeaders.authorizationHeader: 'Bearer $token'},
            compression: CompressionOptions.compressionOff,
            customClient: _UpgradeHttpClient(client, uri),
          );
        }, discardLateResult: (socket) => unawaited(_closeSocket(socket)));
        handshake = null;
        if (_closed || canceled) {
          unawaited(_closeSocket(socket));
          return;
        }
        activeSocket = socket;
        _sockets.add(socket);
        if (pingInterval != null) socket.pingInterval = pingInterval;
        onConnected?.call(socket);
        await stream.addStream(
          socket.transform(
            StreamTransformer<dynamic, T>.fromHandlers(
              handleData: (frame, sink) {
                // dart:io delivers complete messages; bound work before JSON decoding.
                if (frame is! String || frame.length > maxFrameChars) return;
                try {
                  final value = parse(jsonDecode(frame));
                  if (value != null) sink.add(value);
                } on FormatException {
                  // An invalid message does not invalidate the connection.
                } on ApiException {
                  // Ignore messages that do not match the expected schema.
                }
              },
              handleError: (_, _, sink) {
                if (!canceled && !_closed) sink.addError(_transportError);
              },
            ),
          ),
          cancelOnError: true,
        );
      } on ApiException catch (error) {
        if (!canceled && !_closed) stream.addError(error);
      } finally {
        if (activeSocket case final socket?) _closeActiveSocket(socket);
        unawaited(stream.close());
      }
    }

    stream = StreamController(
      onListen: () => unawaited(connect()),
      onCancel: () {
        canceled = true;
        if (handshake case final client?) _releaseClient(client);
        if (activeSocket case final socket?) _closeActiveSocket(socket);
      },
    );
    return stream.stream;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    for (final client in _clients.toList()) {
      _releaseClient(client);
    }
    for (final socket in _sockets.toList()) {
      _closeActiveSocket(socket);
    }
  }

  Future<({Uri uri, String? token})> _endpoint(
    List<String> path, [
    Map<String, String>? query,
  ]) async {
    final (uri: base, :token) = await _resolveConnection();
    return (
      uri: base.replace(
        path: '/api/v1/${path.map(Uri.encodeComponent).join('/')}',
        queryParameters: query,
      ),
      token: token,
    );
  }

  Future<Object?> _request(
    String method,
    List<String> path, {
    Map<String, String>? query,
    Object? body,
    Duration timeout = _requestTimeout,
    bool expectNoContent = false,
    String? sshSessionToken,
    int maxRequestBytes = _maxRequestBytes,
    int maxResponseBytes = _maxResponseBytes,
  }) async {
    final encoded = switch (body) {
      null => null,
      ManagementJsonSource(:final text) => utf8.encode(text),
      _ => utf8.encode(jsonEncode(body)),
    };
    if (encoded != null && encoded.length > maxRequestBytes) {
      throw _requestTooLarge;
    }
    return _withClient(timeout, (client) async {
      final request = await _openAuthorized(
        client,
        method,
        path,
        query: query,
        sshSessionToken: sshSessionToken,
      );
      if (encoded != null) {
        request.headers.contentType = ContentType.json;
        request.contentLength = encoded.length;
        request.add(encoded);
      }
      final response = await _checkedResponse(request, path: path);
      final status = response.statusCode;
      if (expectNoContent) {
        if (status != HttpStatus.noContent) throw _invalidResponse;
        return null;
      }

      return _decodeJson(await _readResponseBytes(response, maxResponseBytes));
    });
  }

  Future<HttpClientRequest> _openAuthorized(
    HttpClient client,
    String method,
    List<String> path, {
    Map<String, String>? query,
    String? sshSessionToken,
    String accept = 'application/json',
  }) async {
    final (:uri, :token) = await _endpoint(path, query);
    final request = await _openDirect(client, method, uri);
    request.headers.set(HttpHeaders.acceptHeader, accept);
    if (token != null) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    if (sshSessionToken != null) {
      request.headers.set('X-SSH-Session-Token', sshSessionToken);
    }
    return request;
  }

  static Future<HttpClientResponse> _checkedResponse(
    HttpClientRequest request, {
    List<String>? path,
  }) async {
    final response = await request.close();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      if (path case ['settings', 'proxy-mode'] || ['settings', 'traffic-bypass']
          when response.statusCode == HttpStatus.conflict) {
        Object? data;
        try {
          data = _decodeJson(await _readResponseBytes(response, 8192));
        } catch (_) {
          throw _httpError(response.statusCode);
        }
        if (data case {'error': {'code': final String code}}) {
          if (code == 'DEVICE_MODE_CONFIRMATION_REQUIRED' ||
              code == 'DEVICE_PROTECTION_CONFIRMATION_REQUIRED') {
            throw ApiException(
              code == 'DEVICE_MODE_CONFIRMATION_REQUIRED'
                  ? strings.configPending
                  : strings.configGuardReview,
              statusCode: response.statusCode,
              code: code,
            );
          }
        }
      }
      if (path
          case ['config', 'default' || 'generate'] ||
              ['core', 'start' || 'reload-config']
          when response.statusCode == HttpStatus.conflict &&
              response.headers.contentType?.mimeType == 'application/json') {
        Object? data;
        try {
          data = _decodeJson(await _readResponseBytes(response, 8192));
        } catch (_) {
          throw _httpError(response.statusCode);
        }
        if (data case {'error': {'code': 'NO_ENABLED_NODES'}}) {
          throw ApiException(
            strings.enableNodeFirst,
            statusCode: response.statusCode,
            code: 'NO_ENABLED_NODES',
          );
        }
        if (data case {'error': {'code': 'CONFIG_CONFIRMATION_REQUIRED'}}) {
          throw ApiException(
            strings.configPending,
            statusCode: response.statusCode,
            code: 'CONFIG_CONFIRMATION_REQUIRED',
          );
        }
      }
      if (path case ['config', 'generate']
          when response.statusCode == HttpStatus.badRequest ||
              response.statusCode == HttpStatus.internalServerError) {
        throw await _generationHttpError(response);
      }
      if (path case ['app', 'update'] || ['ai', ...]) {
        String? code;
        try {
          final data = _decodeJson(await _readResponseBytes(response, 8192));
          if (data case {'error': {'code': final String value}}
              when (path.first == 'ai'
                      ? RegExp(r'^AI_[A-Z_]{1,64}$')
                      : RegExp(r'^APP_UPDATE_[A-Z_]{1,64}$'))
                  .hasMatch(value)) {
            code = value;
          }
        } catch (_) {
          throw _httpError(response.statusCode);
        }
        throw ApiException(
          _httpError(response.statusCode).message,
          statusCode: response.statusCode,
          code: code,
        );
      }
      if (path case ['acktier', ...] when response.statusCode >= 400) {
        throw await _ackTierHttpError(response);
      }
      if (path
          case final List<String> advancedPath &&
              ['advanced', 'node-exposures' || 'ssh', ...]
          when response.statusCode >= 400) {
        throw await _advancedHttpError(response, advancedPath);
      }
      throw _httpError(response.statusCode);
    }
    return response;
  }

  static Future<Uint8List> _readResponseBytes(
    HttpClientResponse response,
    int limit,
  ) async {
    final tooLarge = ApiException(strings.ackwrapApiRespondedTooMuch);
    if (response.contentLength > limit) throw tooLarge;
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (chunk.length > limit - bytes.length) throw tooLarge;
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  static final _jsonDecoder = utf8.decoder.fuse(json.decoder);

  static Object? _decodeJson(Uint8List bytes) {
    try {
      return _jsonDecoder.convert(bytes);
    } on FormatException {
      throw _invalidResponse;
    }
  }

  Future<void> _action(
    String method,
    List<String> path, {
    Map<String, Object?>? body,
    Duration timeout = _requestTimeout,
  }) async {
    final data = await _request(method, path, body: body, timeout: timeout);
    if (data case {'success': true}) return;
    throw _invalidResponse;
  }

  Future<T> _withClient<T>(
    Duration timeout,
    Future<T> Function(HttpClient) operation, {
    void Function(T)? discardLateResult,
  }) async {
    if (_closed) throw _closedClient;
    // Scope the client to one request so a deadline or close() can abort
    // a stalled response body without disrupting another request.
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 3)
      ..autoUncompress = false
      ..findProxy = (_) => 'DIRECT';
    if (_managedSocketPath case final path?) {
      // The service owns the socket's directory. Never send these credentials
      // over TCP if the socket is unavailable.
      client.connectionFactory = (_, _, _) => Socket.startConnect(
        InternetAddress(path, type: InternetAddressType.unix),
        0,
      );
    }
    _clients.add(client);
    try {
      final pending = operation(client);
      try {
        return await pending.timeout(timeout);
      } on TimeoutException {
        if (discardLateResult != null) {
          unawaited(pending.then<void>(discardLateResult, onError: (_, _) {}));
        }
        throw _ApiTimeout();
      }
    } on ApiException {
      rethrow;
    } on WebSocketException catch (error) {
      final status = error.httpStatusCode;
      if (status != null && status >= 300) throw _httpError(status);
      throw ApiException(strings.ackwrapRealtimeConnectionFailed);
    } catch (_) {
      // Do not pass through server bodies, handshake details, or IO errors.
      throw _closed ? _closedClient : _transportError;
    } finally {
      _releaseClient(client);
    }
  }

  static ApiException _httpError(int status) => ApiException(switch (status) {
    HttpStatus.unauthorized => strings.apiTokenMissingOrInvalidHttp,
    HttpStatus.forbidden => strings.ackwrapApiRefusedAccessHttp403,
    >= 300 && < 400 => strings.ackwrapApiDoesNotAllowReorientation(
      status.toString(),
    ),
    _ => strings.ackwrapApiRequestFailedHttp(status.toString()),
  }, statusCode: status);

  _SavedSubscription _parseSubscription(Object? data) {
    if (data
        case {
          'id': final int id,
          'name': final String name,
          'url': final String url,
          'node_count': final int count,
          'sync_status': final String status,
          'sync_progress': final num progress,
          'user_agent': final String userAgent,
          'sync_mode': final String syncMode,
          'sync_time': final String syncTime,
          'sync_weekday': final int syncWeekday,
          'sync_timeout_seconds': final int syncTimeout,
          'sync_interval_minutes': final int syncInterval,
          'expire_at': final int expiry,
        }
        when id > 0 &&
            url.isNotEmpty &&
            count >= 0 &&
            progress >= 0 &&
            progress <= 100) {
      return _SavedSubscription(
        {
          'url': url,
          'user_agent': userAgent,
          'sync_mode': syncMode,
          'sync_time': syncTime,
          'sync_weekday': syncWeekday,
          'sync_timeout_seconds': syncTimeout,
          'sync_interval_minutes': syncInterval,
          'expire_at': expiry,
        },
        id: id,
        name: _redactText(name),
        syncStatus: _redactText(status),
        nodeCount: count,
        syncProgress: progress.toDouble(),
        lastSync: _parseOptionalTime(data['last_sync_at'], zeroIsNull: true),
        isManual: url == _manualSubscriptionUrl,
      );
    }
    throw _invalidResponse;
  }

  static String _validateSubscriptionUrl(String input) {
    if (input.length > _maxRequestBytes) throw _requestTooLarge;
    final scheme = _subscriptionScheme.matchAsPrefix(input);
    final uri = Uri.tryParse(input);
    if (scheme == null ||
        uri == null ||
        uri.host.isEmpty ||
        _urlWhitespace.hasMatch(input)) {
      throw ApiException(strings.enterValidHttpOrHtpsSubscription);
    }
    // The backend expects a lowercase scheme; do not reserialize signed URLs.
    return '${input.substring(0, scheme.end).toLowerCase()}${input.substring(scheme.end)}';
  }

  DesktopNode _parseNode(Object? data) {
    if (data case {
      'uid': final String uid,
      'name': final String name,
      'type': final String protocol,
      'subscription_name': final String source,
      'enabled': final bool enabled,
      'preferred': final bool preferred,
    } when _isNodeUid(uid)) {
      final latency = data['latency_ms'];
      if (latency == null || (latency is int && latency >= 0)) {
        final milliseconds = latency as int?;
        return DesktopNode(
          id: switch (data['id']) {
            final int id when id > 0 => id,
            _ => null,
          },
          uid: uid,
          name: _safeNodeName(name, data['server']),
          protocol: _redactText(protocol),
          source: _redactText(source),
          enabled: enabled,
          preferred: preferred,
          latencyMs: milliseconds == 0 ? null : milliseconds,
        );
      }
    }
    throw _invalidResponse;
  }

  String _safeNodeName(String name, Object? server) {
    // Several parsers fall back to the host for unnamed nodes, including
    // single-label hosts that cannot be recognized by a URL pattern.
    if (server is String &&
        server.isNotEmpty &&
        name.trim().toLowerCase() == server.trim().toLowerCase()) {
      return strings.unnamedNode;
    }
    return _redactText(name);
  }

  static bool _isNodeUid(String uid) =>
      uid.isNotEmpty &&
      uid == uid.trim() &&
      uid != '.' &&
      uid != '..' &&
      !_invalidNodeUidChars.hasMatch(uid);

  static void _checkNodeUid(String uid) {
    if (!_isNodeUid(uid)) throw ApiException(strings.nodeNumberInvalid);
  }

  static Map<String, Object?> _nodeImportBody(String content) {
    if (content.length > _maxRequestBytes) throw _requestTooLarge;
    if (content.trim().isEmpty) {
      throw ApiException(strings.enterContentsOfNodeToImport);
    }
    return {'content': content};
  }

  static DesktopConfigFile _parseConfigFile(Object? data) {
    if (data case {
      'name': final String name,
      'active': final bool active,
      'size_bytes': final int sizeBytes,
    } when name.isNotEmpty && sizeBytes >= 0) {
      return DesktopConfigFile(
        name: name,
        active: active,
        sizeBytes: sizeBytes,
        updatedAt: _parseOptionalTime(data['updated_at']),
      );
    }
    throw _invalidResponse;
  }

  static final _backupDatePattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  static DesktopConfigBackup _parseConfigBackup(Object? data) {
    if (data
        case {
          'config_name': final String configName,
          'file_name': final String fileName,
          'backup_date': final String date,
          'size_bytes': final int sizeBytes,
          'created_at': final int createdAt,
        }
        when sizeBytes >= 0 &&
            _backupDatePattern.hasMatch(date) &&
            fileName == '$configName.${date.replaceAll('-', '')}.bak.json') {
      // Keep only verified basenames and metadata. The API's `path` is
      // an absolute server path and must not reach the UI.
      if (configName ==
              _configFileName(configName, normalizeExtension: false) &&
          (configName.toLowerCase().endsWith('.json'))) {
        return (
          configName: configName,
          fileName: fileName,
          sizeBytes: sizeBytes,
          createdAt: _parseOptionalTime(createdAt)!,
        );
      }
    }
    throw _invalidResponse;
  }

  // Keep in sync with the backend's normalizeConfigFileName. SetActiveConfig
  // keeps the requested extension case when selecting an existing file.
  static String _configFileName(
    String input, {
    bool normalizeExtension = true,
  }) {
    final invalidName = ApiException(
      strings.enterValidJsonFilenameInConfiguration,
    );
    var name = input.trim();
    if (name.isEmpty || _invalidFileNameChars.hasMatch(name)) throw invalidName;
    var extensionIndex = name.lastIndexOf('.');
    if (extensionIndex == -1) {
      extensionIndex = name.length;
      name += '.json';
    }
    final stem = name.substring(0, extensionIndex);
    if (name.runes.length > 128 ||
        name.substring(extensionIndex).toUpperCase() != '.JSON' ||
        stem.isEmpty ||
        stem.endsWith('.') ||
        stem.endsWith(' ') ||
        _reservedFileStem.hasMatch(stem.split('.').first.toUpperCase())) {
      throw invalidName;
    }
    final normalized = '$stem.json';
    final lower = normalized.toLowerCase();
    if (lower.endsWith('.bak.json') || lower.startsWith('config.backup.')) {
      throw invalidName;
    }
    return normalizeExtension ? normalized : name;
  }

  static DateTime? _parseOptionalTime(
    Object? value, {
    bool zeroIsNull = false,
  }) {
    if (value == null) return null;
    if (value is! int ||
        value < -_maxDateMilliseconds ||
        value > _maxDateMilliseconds) {
      throw _invalidResponse;
    }
    if (zeroIsNull && value == 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
  }

  LogEntry _parseLog(Object? data, LogSource source) {
    final messageKey = source == LogSource.core ? 'line' : 'message';
    if (data case {
      'id': final int id,
      'time': final int time,
      'level': final String level,
    } when time >= -_maxDateMilliseconds && time <= _maxDateMilliseconds) {
      final message = data[messageKey];
      final tag = source == LogSource.app ? data['tag'] : null;
      if (message is String && (tag == null || tag is String)) {
        return LogEntry(
          id: id,
          time: DateTime.fromMillisecondsSinceEpoch(time, isUtc: true),
          level: _redactText(level),
          message: _redactText(message),
          tag: tag is String ? _redactText(tag) : null,
        );
      }
    }
    throw _invalidResponse;
  }

  RealtimeEvent? _parseEvent(Object? data, LogSource? Function()? logSource) {
    if (data case {'type': final String type}) {
      return switch (type) {
        'ai.alert' => switch (data['data']) {
          {'id': final String id} when id.isNotEmpty && id.length <= 128 =>
            RealtimeEvent(type: type, aiAlertId: id),
          _ => null,
        },
        'ai.gateway' ||
        'ai.provider' ||
        'ai.route' ||
        'ai.inflight' ||
        'ai.request' ||
        'ai.budget' ||
        'ai.quota' => RealtimeEvent(type: type),
        'config.reconcile' => switch (data['data']) {
          final Map<String, dynamic> state => RealtimeEvent(
            type: type,
            reconcile: state,
          ),
          _ => null,
        },
        'runtime.status' || 'core.status' => RealtimeEvent(
          type: type,
          runtimeStatus: switch (data['data']) {
            {'status': final String value} => value,
            _ => null,
          },
        ),
        'geo.rules' ||
        'config.status' ||
        'node_group.updated' ||
        'route_rule_subscription.sync' ||
        'route_rule_subscription.sync_all' ||
        'subscription.sync_all' => RealtimeEvent(type: type),
        'geo.sync_all' => switch (data['data']) {
          {
            'status': 'completed',
            'total': final int total,
            'failed': final int failed,
          }
              when failed >= 0 && failed <= total =>
            RealtimeEvent(type: type, geoSyncFailures: failed),
          _ => null,
        },
        'geo.sync' => switch (data['data']) {
          {
            'id': final int id,
            'status': final String status,
            'progress': final num progress,
          }
              when id > 0 &&
                  const {'syncing', 'updated', 'failed'}.contains(status) &&
                  progress >= 0 &&
                  progress <= 100 =>
            RealtimeEvent(
              type: type,
              geoSync: (id: id, status: status, progress: progress.toDouble()),
            ),
          _ => null,
        },
        'subscription.sync' => RealtimeEvent(
          type: type,
          subscriptionStatus: switch (data['data']) {
            {'status': final String value} => value,
            _ => null,
          },
        ),
        'node.traceroute' => switch (NodeTraceEvent.decode(data['data'])) {
          final trace? => RealtimeEvent(type: type, trace: trace),
          _ => null,
        },
        // The session can switch pages or sources without reopening the socket.
        'core.log' when logSource != null && logSource() != LogSource.core => null,
        'tool.log' when logSource != null && logSource() != LogSource.app => null,
        'core.log' || 'tool.log' => RealtimeEvent(
          type: type,
          log: _parseLog(
            data['data'],
            type == 'core.log' ? LogSource.core : LogSource.app,
          ),
        ),
        _ => null,
      };
    }
    return null;
  }

  static TrafficSample? _parseTraffic(Object? data) {
    if (data case {
      'up': final int up,
      'down': final int down,
    } when up >= 0 && down >= 0) {
      return TrafficSample(up: up, down: down);
    }
    return null;
  }

  String _redactText(String value) {
    final redacted = value
        .replaceAll(_logUrl, '[REDACTED]')
        .replaceAllMapped(_logAuth, (match) => '${match[1]}[REDACTED]')
        .replaceAllMapped(_logCredential, (match) => '${match[1]}[REDACTED]');
    final token = _token;
    return token == null ? redacted : redacted.replaceAll(token, '[REDACTED]');
  }

  void _releaseClient(HttpClient client) {
    if (_clients.remove(client)) client.close(force: true);
  }

  void _closeActiveSocket(WebSocket socket) {
    if (_sockets.remove(socket)) unawaited(_closeSocket(socket));
  }

  static Future<void> _closeSocket(WebSocket socket) async {
    try {
      socket.pingInterval = null;
      await socket.close(WebSocketStatus.goingAway);
    } catch (_) {
      // The socket may already have been disconnected by the peer.
    }
  }
}

final class _SavedSubscription extends DesktopSubscription {
  const _SavedSubscription(
    this._settings, {
    required super.id,
    required super.name,
    required super.syncStatus,
    required super.nodeCount,
    required super.syncProgress,
    required super.lastSync,
    required super.isManual,
  });

  final Map<String, Object?> _settings;
}

Future<HttpClientRequest> _openDirect(
  HttpClient client,
  String method,
  Uri uri,
) async {
  final request = await client.openUrl(method, uri);
  request.followRedirects = false;
  request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
  return request;
}

// dart:io's WebSocket.connect uses openUrl on its custom client. Keep its
// handshake validation but use the fixed, validated URL and forbid redirects.
final class _UpgradeHttpClient implements HttpClient {
  _UpgradeHttpClient(this._client, this._uri);

  final HttpClient _client;
  final Uri _uri;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      _openDirect(_client, method, _uri);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
