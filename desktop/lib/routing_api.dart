import 'dart:io' show InternetAddress, InternetAddressType;

import 'ackwrap_api.dart' show ApiException;
import 'library_label.dart';
import 'workspace_request.dart';

enum ManualRouteType {
  domain('domain'),
  domainSuffix('domain_suffix'),
  domainKeyword('domain_keyword'),
  ipCidr('ip_cidr');

  const ManualRouteType(this.wireName);

  final String wireName;
}

enum ManualRouteAction {
  direct('direct'),
  block('block');

  const ManualRouteAction(this.wireName);

  final String wireName;
}

const _systemNames = {'广告拦截', '全球直连', '最终策略'};
const _reservedOutbounds = {'direct', 'proxy', 'block', 'reject', 'bypass'};

class DesktopRouteRule {
  const DesktopRouteRule._({
    required this.id,
    required this.name,
    required this.enabled,
    required this.priority,
    required this.ruleType,
    required this.values,
    required this.directDomains,
    required this.outbound,
    required this.invert,
    required this.systemKey,
    required this.isSystem,
  });

  final int id;
  final String name;
  final bool enabled;
  final int priority;
  final String ruleType;
  final List<String> values, directDomains;
  final String outbound;
  final bool invert;
  final String? systemKey;
  final bool isSystem;

  bool get isFinal =>
      systemKey == 'global_direct' ||
      ruleType == 'fallback' ||
      ruleType == 'final';

  bool get isSystemRule =>
      isSystem ||
      (systemKey?.isNotEmpty ?? false) ||
      isFinal ||
      _systemNames.contains(name.trim());

  bool get isDeviceRule => ruleType == 'source_ip_cidr';

  ManualRouteType? get manualType => ManualRouteType.values
      .where((type) => type.wireName == ruleType)
      .firstOrNull;

  ManualRouteAction? get manualAction => ManualRouteAction.values
      .where((action) => action.wireName == outbound)
      .firstOrNull;

  // A proxy rule can own a strategy, and changing its outbound or deleting it
  // would affect that binding. The desktop editor only writes simple rules.
  bool get canEdit =>
      !isSystemRule &&
      manualType != null &&
      manualAction != null &&
      directDomains.isEmpty;

  bool _sameEditableSnapshot(DesktopRouteRule other) =>
      canEdit &&
      other.canEdit &&
      id == other.id &&
      name == other.name &&
      enabled == other.enabled &&
      priority == other.priority &&
      ruleType == other.ruleType &&
      outbound == other.outbound &&
      invert == other.invert &&
      values.length == other.values.length &&
      values.indexed.every((entry) => entry.$2 == other.values[entry.$1]);
}

class RouteRuleDraft {
  RouteRuleDraft({
    required String name,
    required this.type,
    required Iterable<String> values,
    required this.action,
    required this.enabled,
    required this.invert,
  }) : name = name.trim(),
       values = List.unmodifiable(
         values
             .map((value) => value.trim())
             .where((value) => value.isNotEmpty)
             .toSet(),
       );

  final String name;
  final ManualRouteType type;
  final List<String> values;
  final ManualRouteAction action;
  final bool enabled, invert;

  static String? validateName(String? input) {
    final name = input?.trim() ?? '';
    if (name.isEmpty) return '请输入规则名称。';
    if (_systemNames.contains(name) ||
        _reservedOutbounds.contains(name.toLowerCase())) {
      return '此名称由系统保留，请换一个名称。';
    }
    return null;
  }

  static String? validateValues(ManualRouteType type, Iterable<String> input) {
    final values = input
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty);
    if (values.isEmpty) return '请输入至少一个匹配值。';
    if (type == ManualRouteType.ipCidr && !values.every(_isIpOrPrefix)) {
      return '请每行输入一个有效的 IPv4 / IPv6 地址或 CIDR。';
    }
    return null;
  }

  static final _cidrLength = RegExp(r'^(0|[1-9][0-9]{0,2})$');

  static bool _isIpOrPrefix(String value) {
    final parts = value.split('/');
    if (parts.length > 2) return false;
    final address = InternetAddress.tryParse(parts.first);
    if (address == null) return false;
    if (parts.length == 1) return true;
    final length = parts[1];
    return _cidrLength.hasMatch(length) &&
        int.parse(length) <=
            (address.type == InternetAddressType.IPv4 ? 32 : 128);
  }

  Map<String, Object?> _body(int priority) {
    final error = validateName(name) ?? validateValues(type, values);
    if (error != null) throw ArgumentError(error);
    return {
      'name': name,
      'enabled': enabled,
      'priority': priority,
      'rule_type': type.wireName,
      'values': values,
      'outbound': action.wireName,
      'invert': invert,
    };
  }
}

/// The rule no longer matches the snapshot shown before the action.
class RouteRuleChanged implements Exception {
  const RouteRuleChanged();
}

class DesktopRouteSubscription {
  const DesktopRouteSubscription._({
    required this.id,
    required this.name,
    required this.tag,
    required this.enabled,
    required this.format,
    required this.syncStatus,
    required this.syncProgress,
    required this.useProxy,
    required this.syncMode,
    required this.syncTime,
    required this.syncDay,
  });

  final int id;
  final String name, tag, format, syncStatus, syncMode, syncTime;
  final int? syncDay;
  final bool enabled;
  final bool? useProxy;
  final double syncProgress;
}

class DesktopGeoAsset {
  const DesktopGeoAsset._(
    this.name,
    this.type,
    this.available,
    this.syncStatus,
  );

  final String name, type, syncStatus;
  final bool available;
}

class RoutingApi {
  RoutingApi(this._request);

  final WorkspaceRequest _request;
  static const _rulesPath = ['rules'];
  static const _invalidResponse = ApiException('响应不符合 Ackwrap 路由规则 API 格式。');
  static final _unsafeSubscriptionName = RegExp(r'[@?=#/\\]');
  static final _subscriptionTag = RegExp(r'^[a-zA-Z0-9_-]+$');
  static final _syncTime = RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d$');

  Future<List<DesktopRouteRule>> listRules() async {
    final data = await _request('GET', _rulesPath);
    if (data is! List) throw _invalidResponse;
    final rules = data.map(_parseRule).toList(growable: false);
    if (rules.map((rule) => rule.id).toSet().length != rules.length) {
      throw _invalidResponse;
    }
    // Preserve the server order (priority, then ID).
    return List.unmodifiable(rules);
  }

  /// Reads existing metadata from Ackwrap without fetching subscription content.
  Future<List<DesktopRouteSubscription>> listRuleSubscriptions() async {
    final data = await _request('GET', ['rules', 'subscriptions']);
    if (data is! List) throw _invalidResponse;
    return List.unmodifiable(data.map(_parseSubscription));
  }

  /// Reads status from the local store, without updating or querying Geo data.
  Future<List<DesktopGeoAsset>> listGeoAssets() async {
    final data = await _request('GET', ['rules', 'geo']);
    if (data is! List) throw _invalidResponse;
    return List.unmodifiable(
      data.map((item) {
        if (item case {
          'id': final int id,
          'name': final String name,
          'type': final String type,
          'available': final bool available,
          'sync_status': final String status,
        } when id > 0) {
          return DesktopGeoAsset._(
            libraryDisplayLabel(name, 'Geo 数据库 #$id'),
            switch (type) {
              'geoip' => 'GeoIP',
              'geosite' => 'GeoSite',
              _ => 'Geo',
            },
            available,
            status,
          );
        }
        throw _invalidResponse;
      }),
    );
  }

  Future<DesktopRouteRule> createRule(RouteRuleDraft draft) async {
    // Zero asks the server to append before the fixed final strategy.
    return _parseRule(await _request('POST', _rulesPath, body: draft._body(0)));
  }

  Future<DesktopRouteRule> updateRule(
    DesktopRouteRule existing,
    RouteRuleDraft draft,
  ) async {
    final body = draft._body(existing.priority);
    await _requireCurrent(existing);
    final result = _parseRule(
      await _request('PUT', ['rules', '${existing.id}'], body: body),
    );
    if (result.id != existing.id) throw _invalidResponse;
    return result;
  }

  Future<DesktopRouteRule> setEnabled(
    DesktopRouteRule existing,
    bool enabled,
  ) async {
    _requireEditable(existing);
    if (existing.enabled == enabled) return existing;
    return updateRule(
      existing,
      RouteRuleDraft(
        name: existing.name,
        type: existing.manualType!,
        values: existing.values,
        action: existing.manualAction!,
        enabled: enabled,
        invert: existing.invert,
      ),
    );
  }

  Future<void> deleteRule(DesktopRouteRule existing) async {
    await _requireCurrent(existing);
    final result = await _request('DELETE', ['rules', '${existing.id}']);
    if (result case {'success': true}) return;
    throw _invalidResponse;
  }

  void _requireEditable(DesktopRouteRule rule) {
    if (!rule.canEdit) throw UnsupportedError('该路由规则只能查看。');
  }

  Future<void> _requireCurrent(DesktopRouteRule rule) async {
    _requireEditable(rule);
    // PUT replaces the rule and DELETE also removes any bound strategy.
    // The API has no version precondition; re-read before writing so we don't
    // overwrite an observed change made in another client while editing.
    final latest = (await listRules())
        .where((candidate) => candidate.id == rule.id)
        .firstOrNull;
    if (latest == null || !rule._sameEditableSnapshot(latest)) {
      throw const RouteRuleChanged();
    }
  }

  static DesktopRouteRule _parseRule(Object? data) {
    if (data case {
      'id': final int id,
      'name': final String name,
      'enabled': final bool enabled,
      'priority': final int priority,
      'rule_type': final String ruleType,
      'values': final Object? values,
      'outbound': final String outbound,
      'invert': final bool invert,
      'is_system': final bool isSystem,
    } when id > 0) {
      final systemKey = data['system_key'];
      if (systemKey != null && systemKey is! String) throw _invalidResponse;
      return DesktopRouteRule._(
        id: id,
        name: name,
        enabled: enabled,
        priority: priority,
        ruleType: ruleType,
        values: _stringList(values),
        directDomains: _stringList(data['direct_domains']),
        outbound: outbound,
        invert: invert,
        systemKey: systemKey as String?,
        isSystem: isSystem,
      );
    }
    throw _invalidResponse;
  }

  static DesktopRouteSubscription _parseSubscription(Object? data) {
    if (data case {
      'id': final int id,
      'name': final String rawName,
      'tag': final String tag,
      'enabled': final bool enabled,
      'format': final String format,
      'sync_status': final String status,
      'sync_progress': final num progress,
    } when id > 0 && progress >= 0 && progress <= 100) {
      final time = data['sync_time'];
      return DesktopRouteSubscription._(
        id: id,
        name: _unsafeSubscriptionName.hasMatch(rawName)
            ? '规则订阅 #$id'
            : libraryDisplayLabel(rawName, '规则订阅 #$id'),
        tag: _subscriptionTag.hasMatch(tag) ? tag : '—',
        enabled: enabled,
        format: const {'auto', 'source', 'binary', 'clash'}.contains(format)
            ? format
            : '—',
        syncStatus: status,
        syncProgress: progress.toDouble(),
        useProxy: switch (data['use_proxy']) {
          final bool value => value,
          _ => null,
        },
        syncMode: switch (data['sync_mode']) {
          final String mode
              when const {'off', 'daily', 'weekly', 'monthly'}.contains(mode) =>
            mode,
          _ => '',
        },
        syncTime: time is String && _syncTime.hasMatch(time) ? time : '—',
        syncDay: switch (data['sync_weekday']) {
          final int day when day >= 0 && day <= 31 => day,
          _ => null,
        },
      );
    }
    throw _invalidResponse;
  }

  static List<String> _stringList(Object? data) {
    if (data == null) return const [];
    if (data is! List || data.any((value) => value is! String)) {
      throw _invalidResponse;
    }
    return List.unmodifiable(data.cast<String>());
  }
}
