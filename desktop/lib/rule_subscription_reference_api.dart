part of 'routing_api.dart';

enum RuleReferenceAction { proxy, direct, bypass, block }

enum RuleStrategySource {
  nodeGroups('node_groups'),
  nodeGroupsAndNodes('node_groups_and_nodes'),
  manual('manual');

  const RuleStrategySource(this.wireName);
  final String wireName;

  String get label => switch (this) {
    nodeGroups => strings.referenceNodeGroup,
    nodeGroupsAndNodes => strings.referenceNodeGroupAndNode,
    manual => strings.selectNodeManually,
  };
}

typedef RuleReferenceStrategy = ({
  NodeGroupKind kind,
  RuleStrategySource source,
  Set<int> groupIds,
  Set<String> nodeUids,
  bool includeDirect,
  bool enabled,
  int tolerance,
});

class RuleReferenceOptions {
  const RuleReferenceOptions._(this.groups, this._testUrl, this._interval);

  final List<NodeGroup> groups;
  final String _testUrl;
  final int _interval;
}

extension RuleSubscriptionReferenceApi on RoutingApi {
  LibraryOptionsApi get referenceNodes => LibraryOptionsApi(_request);

  Future<RuleReferenceOptions> loadRuleReferenceOptions() =>
      _loadRuleReferenceOptions();

  Future<RuleReferenceOptions> _loadRuleReferenceOptions({
    bool devicePolicy = false,
    bool includeEmpty = false,
  }) async {
    final (groups, settings) = await (
      devicePolicy
          ? Future.value(const <NodeGroup>[])
          : NodeGroupsApi(_request).list(),
      _request('GET', ['settings', 'connectivity']),
    ).wait;
    if (settings case {
      'test_url': final String url,
      'interval_seconds': final int interval,
    } when interval >= 60 && interval <= 3600) {
      return RuleReferenceOptions._(
        List.unmodifiable(
          groups.where(
            (group) =>
                group.values.enabled && (includeEmpty || group.count > 0),
          ),
        ),
        url,
        interval,
      );
    }
    throw RoutingApi._invalidResponse;
  }

  Future<DesktopRouteRule> createRuleSubscriptionReference(
    DesktopRouteSubscription existing,
    RuleReferenceAction action, {
    RuleReferenceStrategy? strategy,
    RuleReferenceOptions? options,
  }) async {
    if (RouteRuleDraft.validateName(existing.name) != null ||
        !_subscriptionTag.hasMatch(existing.tag) ||
        (action == RuleReferenceAction.proxy) !=
            (strategy != null && options != null)) {
      throw ArgumentError(strings.referenceRuleNameOrProxyPolicy);
    }
    await RuleSubscriptionsApi(this)._requireSubscriptionCurrent(existing);
    final rules = await listRules();
    if (rules.any(
      (rule) =>
          rule.ruleType == 'rule_set' &&
          rule.outbound == action.name &&
          rule.values.contains(existing.tag),
    )) {
      throw const RuleSubscriptionReferenceExists();
    }
    return RoutingApi._parseRule(
      await _request(
        'POST',
        RoutingApi._rulesPath,
        body: {
          'name': existing.name,
          'enabled': existing.enabled,
          'priority': 0,
          'rule_type': 'rule_set',
          'values': [existing.tag],
          'outbound': action.name,
          'invert': false,
          if (strategy != null && options != null)
            'strategy': _ruleStrategyBody(existing.name, strategy, options),
        },
      ),
    );
  }
}

Map<String, Object?> _ruleStrategyBody(
  String name,
  RuleReferenceStrategy strategy,
  RuleReferenceOptions options, {
  int ruleId = 0,
  bool devicePolicy = false,
  Set<int> currentGroupIds = const {},
}) {
  final manual = strategy.source == RuleStrategySource.manual;
  final direct =
      strategy.kind == NodeGroupKind.selector && strategy.includeDirect;
  final groupIds = manual ? const <int>{} : strategy.groupIds;
  final nodes = manual ? strategy.nodeUids : const <String>{};
  final availableIds = {
    ...currentGroupIds,
    for (final group in options.groups)
      if (group.count > 0) group.id,
  };
  if (devicePolicy &&
      (strategy.kind != NodeGroupKind.selector ||
          !manual ||
          strategy.includeDirect ||
          !strategy.enabled ||
          nodes.length != 1)) {
    throw ArgumentError(strings.devicePolicyMustFixEnabledProxy);
  }
  if ((!direct && groupIds.isEmpty && nodes.isEmpty) ||
      !availableIds.containsAll(groupIds) ||
      !nodes.every(LibraryNodeActions.supportsUid) ||
      strategy.tolerance < 0 ||
      strategy.tolerance > 1000) {
    throw ArgumentError(strings.selectAvailableNodeGroupOrNode);
  }
  return {
    'name': name,
    'type': strategy.kind.name,
    'source_type': strategy.source.wireName,
    'referenced_group_ids': groupIds.toList(growable: false),
    'route_rule_id': ruleId,
    'route_rule_ids': [ruleId],
    'node_uids': [...nodes, if (direct) 'direct'],
    'enabled': strategy.enabled,
    'tolerance': strategy.tolerance,
    'test_url': options._testUrl,
    'test_interval': options._interval,
  };
}
