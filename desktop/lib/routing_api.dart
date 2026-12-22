import 'dart:convert';
import 'dart:io' show InternetAddress, InternetAddressType;

import 'ackwrap_api.dart' show ApiException;
import 'library_label.dart';
import 'library_node_actions.dart';
import 'library_options_api.dart';
import 'management_routes.dart';
import 'node_groups_api.dart';
import 'reorder_ids.dart';
import 'workspace_request.dart';
import 'l10n/desktop_language.dart';

part 'geo_database_api.dart';
part 'mixed_route_rule.dart';
part 'rule_sharing_api.dart';
part 'rule_strategy_api.dart';
part 'rule_subscriptions_api.dart';
part 'rule_subscription_reference_api.dart';

enum ManualRouteType {
  domain('domain'),
  domainSuffix('domain_suffix'),
  domainKeyword('domain_keyword'),
  ipCidr('ip_cidr'),
  processName('process_name'),
  geoIp('geoip'),
  geoSite('geosite'),
  ruleSet('rule_set'),
  mixed('mixed');

  const ManualRouteType(this.wireName);

  final String wireName;
  bool get isGeo => this == geoIp || this == geoSite;
  bool get supportsStandaloneEditor => this != processName && this != ruleSet;
  bool get supportsAdvancedActions => isGeo || this == mixed;

  static ManualRouteType? fromWireName(String name) =>
      values.where((type) => type.wireName == name).firstOrNull;
}

enum ManualRouteAction {
  direct('direct'),
  proxy('proxy'),
  bypass('bypass'),
  block('block');

  const ManualRouteAction(this.wireName);

  final String wireName;
  bool get isSimple => this == direct || this == block;
}

// Older backends identify these reserved rules by their stored names.
const _adBlockName = '广告拦截';
const _legacyFinalNames = {'全球直连', '最终策略'};
const _systemNames = {_adBlockName, ..._legacyFinalNames};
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
      ruleType == 'final' ||
      (isSystem && _legacyFinalNames.contains(name));

  bool get isProtected => isSystem || (systemKey?.isNotEmpty ?? false);

  bool get isSystemRule =>
      isProtected || isFinal || _systemNames.contains(name.trim());

  bool get isDeviceRule => ruleType == 'source_ip_cidr';

  bool get canEditStrategy => !isSystemRule && outbound == 'proxy';

  bool get isAdBlock =>
      systemKey == 'ad_block' || (isSystemRule && name.trim() == _adBlockName);

  bool get fixedOrder => isFinal || isAdBlock;

  ManualRouteType? get manualType {
    final type = ManualRouteType.fromWireName(ruleType);
    return type?.supportsStandaloneEditor == true ? type : null;
  }

  ManualRouteAction? get manualAction => ManualRouteAction.values
      .where((action) => action.wireName == outbound)
      .firstOrNull;

  bool get canEdit {
    final type = manualType, action = manualAction;
    return !isSystemRule &&
        type != null &&
        action != null &&
        (type.supportsAdvancedActions || action.isSimple) &&
        directDomains.isEmpty &&
        (type != ManualRouteType.mixed ||
            values.every((value) => parseMixedRouteCondition(value) != null));
  }

  // Deletion uses backend protection, independent of editor support and legacy labels.
  bool get canDelete => !isProtected;

  bool _sameSnapshot(DesktopRouteRule other) =>
      isSystem == other.isSystem &&
      systemKey == other.systemKey &&
      id == other.id &&
      name == other.name &&
      enabled == other.enabled &&
      priority == other.priority &&
      ruleType == other.ruleType &&
      outbound == other.outbound &&
      invert == other.invert &&
      directDomains.length == other.directDomains.length &&
      directDomains.indexed.every(
        (entry) => entry.$2 == other.directDomains[entry.$1],
      ) &&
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
    if (name.isEmpty) return strings.enterNameOfRule;
    if (_systemNames.contains(name) ||
        _reservedOutbounds.contains(name.toLowerCase())) {
      return strings.thisNameRetainedBySystemChange;
    }
    return null;
  }

  static String? validateValues(ManualRouteType type, Iterable<String> input) {
    final values = input
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty);
    if (values.isEmpty) return strings.enterAtLeastOneMatchingValue;
    if (type == ManualRouteType.mixed) {
      for (final (index, value) in values.indexed) {
        final condition = parseMixedRouteCondition(value);
        if (condition == null) {
          return strings.matchingTypeForArticleConditionsInvalid(
            (index + 1).toString(),
          );
        }
        final error = validateMixedRouteCondition(
          condition.type,
          condition.value,
        );
        if (error != null) {
          return strings.articleConditions(
            (index + 1).toString(),
            error.toString(),
          );
        }
      }
    }
    if (type == ManualRouteType.ipCidr && !values.every(_isIpOrPrefix)) {
      return strings.enterValidIpv4Ipv6AddressOr2;
    }
    if (type.isGeo && !values.every((value) => validGeoRuleTag(type, value))) {
      return type == ManualRouteType.geoIp
          ? strings.enterGeoipAreaCodeForEach
          : strings.fillOutGeositeClassNameFor;
    }
    return null;
  }

  bool matches(DesktopRouteRule rule) =>
      rule.name == name &&
      rule.ruleType == type.wireName &&
      rule.outbound == action.wireName &&
      rule.enabled == enabled &&
      rule.invert == invert &&
      rule.directDomains.isEmpty &&
      rule.values.length == values.length &&
      values.indexed.every((entry) => entry.$2 == rule.values[entry.$1]);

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
    if (!type.supportsStandaloneEditor ||
        (!type.supportsAdvancedActions && !action.isSimple)) {
      throw UnsupportedError(strings.thisMatchingTypeDoesNotSupport);
    }
    return {
      'name': name,
      'enabled': enabled,
      'priority': priority,
      'rule_type': type.wireName,
      'values': values,
      if (type.supportsAdvancedActions) 'direct_domains': <String>[],
      'outbound': action.wireName,
      'invert': invert,
    };
  }
}

/// The rule no longer matches the snapshot shown before the action.
class RouteRuleChanged implements Exception {
  const RouteRuleChanged();
}

class RouteRuleWriteUnconfirmed implements Exception {
  const RouteRuleWriteUnconfirmed();
}

class RoutingApi {
  RoutingApi(this._request, {this.supportsAutoApply});
  final bool Function()? supportsAutoApply;
  String savedMessage(String automatic) => supportsAutoApply?.call() == false
      ? strings.configManualApply
      : automatic;

  final WorkspaceRequest _request;
  static const _rulesPath = ['rules'];
  static ApiException get _invalidResponse =>
      ApiException(strings.responseDoesNotMatchAciFormat);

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

  Future<List<DesktopRouteRule>> reorderRules(
    List<DesktopRouteRule> snapshot,
    List<int> requested,
  ) async {
    final ids = snapshot.map((row) => row.id).toList();
    final next = List<int>.of(requested);
    if (!isReorderOf(ids, next, {
      for (final row in snapshot)
        if (row.fixedOrder) row.id,
    })) {
      throw const RouteRuleChanged();
    }
    if (sameIdOrder(ids, next)) return snapshot;
    final latest = await listRules();
    if (!sameIdOrder(ids, latest.map((row) => row.id).toList()) ||
        !isReorderOf(ids, next, {
          for (final row in latest)
            if (row.fixedOrder) row.id,
        })) {
      throw const RouteRuleChanged();
    }
    const route = ManagementRoute.postRulesReorder;
    if (await _request(route.method, route.bind(const {}), body: {'ids': next})
        case {'success': true}) {
      final result = await listRules();
      if (sameIdOrder(next, result.map((row) => row.id).toList())) {
        return result;
      }
      throw const RouteRuleChanged();
    }
    throw _invalidResponse;
  }

  Future<DesktopRouteRule> createRule(
    RouteRuleDraft draft, {
    RuleReferenceStrategy? strategy,
    RuleReferenceOptions? options,
  }) async {
    // Zero asks the server to append before the fixed final strategy.
    final body = draft._body(0);
    if (draft.action == ManualRouteAction.proxy) {
      if (strategy == null || options == null) {
        throw ArgumentError(strings.configureProxyPolicy);
      }
      body['strategy'] = _ruleStrategyBody(draft.name, strategy, options);
    }
    return _parseRule(await _request('POST', _rulesPath, body: body));
  }

  Future<DesktopRouteRule> updateRule(
    DesktopRouteRule existing,
    RouteRuleDraft draft,
  ) async {
    final body = draft._body(existing.priority);
    if ((existing.outbound == 'proxy' ||
            draft.action == ManualRouteAction.proxy) &&
        !(existing.outbound == 'proxy' &&
            draft.action == ManualRouteAction.proxy &&
            draft.type.supportsAdvancedActions &&
            draft.name == existing.name)) {
      throw UnsupportedError(strings.changeProxyPolicyBindingInWebui);
    }
    _requireEditable(existing);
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
    if (!existing.canDelete) {
      throw UnsupportedError(strings.routeRuleCannotBeDeleted);
    }
    await _requireCurrent(existing);
    final result = await _request('DELETE', ['rules', '${existing.id}']);
    if (result case {'success': true}) return;
    throw _invalidResponse;
  }

  void _requireEditable(DesktopRouteRule rule) {
    if (!rule.canEdit) {
      throw UnsupportedError(strings.routeRulesCanOnlyBeViewed);
    }
  }

  Future<void> _requireCurrent(DesktopRouteRule rule) async {
    // PUT replaces the rule and DELETE also removes any bound strategy.
    // The API has no version precondition; re-read before writing so we don't
    // overwrite an observed change made in another client while editing.
    final latest = (await listRules())
        .where((candidate) => candidate.id == rule.id)
        .firstOrNull;
    if (latest == null || !rule._sameSnapshot(latest)) {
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

  static List<String> _stringList(Object? data) {
    if (data == null) return const [];
    if (data is! List || data.any((value) => value is! String)) {
      throw _invalidResponse;
    }
    return List.unmodifiable(data.cast<String>());
  }
}
