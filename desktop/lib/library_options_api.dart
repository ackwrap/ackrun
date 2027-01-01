import 'library_label.dart';
import 'library_node_actions.dart';
import 'management_api.dart';
import 'node_groups_api.dart';
import 'node_inspections_api.dart';
import 'source_filter_rules_api.dart';
import 'workspace_request.dart';
import 'l10n/desktop_language.dart';

enum SubscriptionSyncMode { off, daily, weekly, monthly }

class LibrarySubscriptionOptions {
  const LibrarySubscriptionOptions({
    this.userAgent = defaultUserAgent,
    this.mode = SubscriptionSyncMode.off,
    this.time = '',
    this.day = 0,
    this.timeoutSeconds = 60,
  });

  static const defaultUserAgent = 'clash-meta/2.4.0';
  static const minTimeout = 5;
  static const maxTimeout = 300;

  final String userAgent;
  final SubscriptionSyncMode mode;
  final String time;

  /// ISO weekday for weekly schedules, day of the month for monthly schedules.
  final int day;
  final int timeoutSeconds;

  static final _clockTime = RegExp(r'^([01]\d|2[0-3]):[0-5]\d:[0-5]\d$');

  static bool isClockTime(String value) =>
      value.length == 8 && _clockTime.hasMatch(value);

  static bool isTimeout(int value) =>
      value >= minTimeout && value <= maxTimeout;

  static bool isUserAgent(String value) =>
      value.trim().isNotEmpty && !hasLibraryControlCharacters(value);
}

class LibrarySubscription extends DesktopSubscription {
  const LibrarySubscription({
    required super.id,
    required super.name,
    required super.isManual,
    required super.nodeCount,
    required super.syncStatus,
    required super.syncProgress,
    required super.lastSync,
    required this.options,
    required this.trafficUsedBytes,
    required this.trafficTotalBytes,
    this.expiresAt,
  });

  final LibrarySubscriptionOptions options;
  final int trafficUsedBytes;
  final int trafficTotalBytes;
  final DateTime? expiresAt;
}

typedef LibraryUserAgent = ({String value, String label});
typedef LibraryNodeFacet = ({String value, String label, int count});

class LibraryNodeFacets {
  const LibraryNodeFacets({
    required this.total,
    required this.protocols,
    required this.subscriptions,
  });

  final int total;
  final List<LibraryNodeFacet> protocols;
  final List<LibraryNodeFacet> subscriptions;
}

enum LibraryNodeStatus { unknown, available, unavailable }

class LibraryNode extends DesktopNode {
  const LibraryNode({
    super.id,
    required super.uid,
    required super.name,
    required super.protocol,
    required super.source,
    required super.enabled,
    required super.preferred,
    required this.status,
    this.traceHost = '',
    this.serverPort,
    this.subscriptionId,
    this.updatedAt,
    super.latencyMs,
  });

  final LibraryNodeStatus status;
  final String traceHost;
  final int? serverPort;
  final int? subscriptionId;
  final DateTime? updatedAt;
}

/// Optional source and node management used by the native library panes.
class LibraryOptionsApi {
  LibraryOptionsApi(this._request);

  final WorkspaceRequest _request;
  late final nodeFilters = SourceFilterRulesApi(_request);
  late final nodeActions = LibraryNodeActions(_request);
  late final nodeGroups = NodeGroupsApi(_request);
  late final nodeInspections = NodeInspectionsApi(_request);

  static FormatException get _invalidResponse =>
      FormatException(strings.sourceManagementResponseFormatWasWrong);
  static const _manualSource = 'manual://local';
  static final _protocol = RegExp(r'^[a-zA-Z0-9_-]{1,32}$');
  static final _invalidUid = RegExp(r'[/\\\x00-\x1f\x7f-\x9f]');
  static final _urlScheme = RegExp(r'^https?://', caseSensitive: false);
  static final _urlWhitespace = RegExp(r'[\x00-\x20\x7f]');

  Future<List<Object?>> _subscriptionRows() async {
    final data = await _request('GET', ['subscriptions']);
    if (data is List<Object?>) return data;
    throw _invalidResponse;
  }

  Future<List<LibrarySubscription>> listSubscriptions() async =>
      List.unmodifiable((await _subscriptionRows()).map(_parseSubscription));

  Future<List<LibraryUserAgent>> listUserAgents() async {
    final data = await _request('GET', ['subscriptions', 'user-agents']);
    if (data is! List<Object?>) throw _invalidResponse;
    final presets = <String, LibraryUserAgent>{};
    for (final item in data) {
      if (item case {
        'value': final String value,
        'label': final String label,
      } when LibrarySubscriptionOptions.isUserAgent(value)) {
        presets[value] = (
          value: value,
          label: libraryDisplayLabel(
            label,
            strings.preset((presets.length + 1).toString()),
          ),
        );
      } else {
        throw _invalidResponse;
      }
    }
    return List.unmodifiable(presets.values);
  }

  /// Returns whether the backend starts a sync for this creation or URL change.
  Future<bool> saveSubscription({
    int? id,
    required String name,
    String? url,
    required LibrarySubscriptionOptions options,
  }) async {
    final label = name.trim();
    final userAgent = options.userAgent.trim();
    final mode = options.mode;
    final time = mode == SubscriptionSyncMode.off ? '' : options.time;
    final day = switch (mode) {
      SubscriptionSyncMode.weekly ||
      SubscriptionSyncMode.monthly => options.day,
      _ => 0,
    };
    if (label.isEmpty ||
        !LibrarySubscriptionOptions.isUserAgent(options.userAgent) ||
        !LibrarySubscriptionOptions.isTimeout(options.timeoutSeconds) ||
        (mode != SubscriptionSyncMode.off &&
            !LibrarySubscriptionOptions.isClockTime(time)) ||
        (mode == SubscriptionSyncMode.weekly && (day < 1 || day > 7)) ||
        (mode == SubscriptionSyncMode.monthly && (day < 1 || day > 31))) {
      throw FormatException(strings.subscriptionSettingsNotValid);
    }
    if (id != null && id <= 0) {
      throw FormatException(strings.invalidSubscriptionId);
    }

    final replacement = url == null ? null : normalizeSubscriptionUrl(url);
    if ((url != null && replacement == null) ||
        (id == null && replacement == null)) {
      throw FormatException(strings.enterValidHttpOrHtpsSubscription2);
    }
    // PUT requires a full resource. Re-read hidden fields rather than returning
    // a URL to the form or overwriting expiry metadata from a completed sync.
    final current = id == null ? null : await _writableSubscription(id);
    final targetUrl = replacement ?? current!.url;
    final saved = await _request(
      id == null ? 'POST' : 'PUT',
      ['subscriptions', if (id != null) '$id'],
      body: {
        'name': label,
        'url': targetUrl,
        'user_agent': userAgent,
        'sync_mode': mode.name,
        'sync_time': time,
        'sync_weekday': day,
        'sync_timeout_seconds': options.timeoutSeconds,
        if (current != null) ...{
          'sync_interval_minutes': current.interval,
          'expire_at': current.expiry,
        },
      },
    );
    final item = _parseSubscription(saved);
    if (item.isManual || (id != null && item.id != id)) throw _invalidResponse;
    return current == null || current.url != targetUrl;
  }

  Future<({String url, int interval, int expiry})> _writableSubscription(
    int id,
  ) async {
    for (final item in await _subscriptionRows()) {
      if (item case {'id': final int currentId} when currentId == id) {
        if (item case {
          'url': final String url,
          'sync_status': final String status,
          'sync_interval_minutes': final int interval,
          'expire_at': final int expiry,
        } when url.isNotEmpty && interval >= 0) {
          if (url == _manualSource || status == 'syncing') {
            throw StateError(strings.canNotModifyThisMessage);
          }
          return (url: url, interval: interval, expiry: expiry);
        }
        throw _invalidResponse;
      }
    }
    throw StateError(strings.subscriptionNotFoundRefresh);
  }

  /// Lowercase only the scheme; reserializing can invalidate signed links.
  static String? normalizeSubscriptionUrl(String input) {
    final url = input.trim();
    final scheme = _urlScheme.matchAsPrefix(url);
    final uri = Uri.tryParse(url);
    if (scheme == null ||
        uri == null ||
        uri.host.isEmpty ||
        _urlWhitespace.hasMatch(url)) {
      return null;
    }
    return '${url.substring(0, scheme.end).toLowerCase()}${url.substring(scheme.end)}';
  }

  Future<LibraryNodeFacets> getNodeFacets() async {
    final data = await _request('GET', ['nodes', 'facets']);
    if (data case {
      'total': final int total,
      'types': final List<Object?> protocols,
      'subscriptions': final List<Object?> subscriptions,
    } when total >= 0) {
      return LibraryNodeFacets(
        total: total,
        protocols: _parseFacets(
          protocols,
          _protocol.hasMatch,
          strings.unknownProtocol,
        ),
        subscriptions: _parseFacets(
          subscriptions,
          (value) => (int.tryParse(value) ?? 0) > 0,
          strings.unnamedSubscription,
        ),
      );
    }
    throw _invalidResponse;
  }

  Future<DesktopNodePage> listNodes({
    String keyword = '',
    int? subscriptionId,
    String protocol = '',
    LibraryNodeStatus? status,
    bool? enabled,
    bool? preferred,
    int offset = 0,
    int limit = 50,
  }) async {
    if (offset < 0 ||
        limit < 1 ||
        limit > 200 ||
        (subscriptionId != null && subscriptionId <= 0) ||
        (protocol.isNotEmpty && !_protocol.hasMatch(protocol))) {
      throw FormatException(strings.nodeFilterOrPageBreakParameters);
    }
    final filter = keyword.trim();
    final data = await _request(
      'GET',
      ['nodes'],
      query: {
        if (filter.isNotEmpty) 'keyword': filter,
        if (subscriptionId != null) 'subscription_id': '$subscriptionId',
        if (protocol.isNotEmpty) 'type': protocol,
        if (status != null) 'status': status.name,
        if (enabled != null) 'enabled': '$enabled',
        if (preferred != null) 'preferred': '$preferred',
        'offset': '$offset',
        'limit': '$limit',
      },
    );
    if (data case {
      'items': final List<Object?> items,
      'total': final int total,
    } when total >= 0 && items.length <= limit) {
      // Totals and rows are read separately on the server. A concurrent sync
      // can briefly make them disagree.
      return DesktopNodePage(
        items: List.unmodifiable(items.map(_parseNode)),
        total: total,
      );
    }
    throw _invalidResponse;
  }

  static List<LibraryNodeFacet> _parseFacets(
    List<Object?> data,
    bool Function(String) validValue,
    String fallback,
  ) {
    final seen = <String>{};
    final facets = <LibraryNodeFacet>[];
    for (final item in data) {
      if (item case {
        'value': final String value,
        'label': final String label,
        'count': final int count,
      } when validValue(value) && count > 0 && seen.add(value)) {
        facets.add((
          value: value,
          label: libraryDisplayLabel(label, fallback),
          count: count,
        ));
      } else {
        throw _invalidResponse;
      }
    }
    return List.unmodifiable(facets);
  }

  static LibrarySubscription _parseSubscription(Object? data) {
    if (data
        case {
          'id': final int id,
          'name': final String name,
          'url': final String url,
          'user_agent': final String userAgent,
          'sync_mode': final String mode,
          'sync_time': final String time,
          'sync_weekday': final int day,
          'sync_timeout_seconds': final int timeout,
          'sync_status': final String status,
          'sync_progress': final num progress,
          'node_count': final int count,
          'last_sync_at': final int lastSync,
          'traffic_used_bytes': final int trafficUsed,
          'traffic_total_bytes': final int trafficTotal,
          'expire_at': final int expiry,
        }
        when id > 0 &&
            url.isNotEmpty &&
            progress >= 0 &&
            progress <= 100 &&
            count >= 0) {
      final syncMode = switch (mode) {
        'daily' => SubscriptionSyncMode.daily,
        'weekly' => SubscriptionSyncMode.weekly,
        'monthly' => SubscriptionSyncMode.monthly,
        _ => SubscriptionSyncMode.off,
      };
      return LibrarySubscription(
        id: id,
        name: libraryDisplayLabel(name, ''),
        isManual: url == _manualSource,
        nodeCount: count,
        syncStatus: switch (status) {
          'updated' || 'syncing' || 'failed' || 'idle' || 'pending' => status,
          _ => 'unknown',
        },
        syncProgress: progress.toDouble(),
        lastSync: _date(lastSync),
        options: LibrarySubscriptionOptions(
          userAgent: LibrarySubscriptionOptions.isUserAgent(userAgent)
              ? userAgent
              : LibrarySubscriptionOptions.defaultUserAgent,
          mode: syncMode,
          time: time,
          day: day,
          timeoutSeconds: LibrarySubscriptionOptions.isTimeout(timeout)
              ? timeout
              : 60,
        ),
        trafficUsedBytes: trafficUsed,
        trafficTotalBytes: trafficTotal,
        expiresAt: _date(expiry),
      );
    }
    throw _invalidResponse;
  }

  static DateTime? _date(int value) {
    if (value <= 0 || value > 8640000000000000) return null;
    return DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
  }

  static LibraryNode _parseNode(Object? data) {
    if (data
        case {
          'uid': final String uid,
          'name': final String name,
          'type': final String protocol,
          'subscription_name': final String source,
          'enabled': final bool enabled,
          'preferred': final bool preferred,
          'latency_ms': final int latency,
          'status': final String status,
        }
        when uid.isNotEmpty &&
            uid == uid.trim() &&
            uid != '.' &&
            uid != '..' &&
            !_invalidUid.hasMatch(uid) &&
            latency >= 0) {
      final server = data['server'];
      final nameIsServer =
          server is String &&
          name.trim().toLowerCase() == server.trim().toLowerCase();
      return LibraryNode(
        id: switch (data['id']) {
          final int id when id > 0 => id,
          _ => null,
        },
        subscriptionId: switch (data['subscription_id']) {
          final int id when id > 0 => id,
          _ => null,
        },
        uid: uid,
        name: nameIsServer ? '' : libraryDisplayLabel(name, ''),
        traceHost: nodeTraceHost(server),
        serverPort: switch (data['server_port']) {
          final int port when port > 0 && port <= 65535 => port,
          _ => null,
        },
        protocol: _protocol.hasMatch(protocol) ? protocol : '',
        source: libraryDisplayLabel(source, ''),
        enabled: enabled,
        preferred: preferred,
        latencyMs: latency == 0 ? null : latency,
        updatedAt: switch (data['updated_at']) {
          final int value => _date(value),
          _ => null,
        },
        status: switch (status) {
          'available' => LibraryNodeStatus.available,
          'unavailable' => LibraryNodeStatus.unavailable,
          _ => LibraryNodeStatus.unknown,
        },
      );
    }
    throw _invalidResponse;
  }
}
