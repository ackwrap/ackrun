part of 'routing_api.dart';

typedef MixedRouteCondition = ({ManualRouteType type, String value});

MixedRouteCondition? parseMixedRouteCondition(String wire) {
  final separator = wire.indexOf(RegExp(r'[:=]'));
  if (separator < 1) return null;
  final name = wire.substring(0, separator).trim();
  final type = ManualRouteType.fromWireName(name);
  if (type == null || type == ManualRouteType.mixed) return null;
  return (type: type, value: wire.substring(separator + 1).trim());
}

String formatMixedRouteCondition(ManualRouteType type, String value) =>
    '${type.wireName}:${value.trim()}';

String? validateMixedRouteCondition(ManualRouteType type, String value) {
  final text = value.trim();
  if (text.isEmpty) return strings.enterMatchingValueOrDeleteCondition;
  if (hasLibraryControlCharacters(text)) {
    return strings.onlyOneMatchingValueCanBe;
  }
  if (type == ManualRouteType.ipCidr && !RouteRuleDraft._isIpOrPrefix(text)) {
    return strings.enterValidIpv4Ipv6AddressOr;
  }
  if (type.isGeo && !validGeoRuleTag(type, text)) {
    return type == ManualRouteType.geoIp
        ? strings.enterGeoipAreaCodeExcludeUse
        : strings.enterValidGeositeClassName;
  }
  return null;
}

/// Projects the draft into the same grouped rules as the WebUI preview.
List<Map<String, Object?>> previewRouteRuleDraft(
  RouteRuleDraft draft, {
  Iterable<String>? mixedValues,
}) {
  final groups = <String, List<String>>{};
  String geoTag(ManualRouteType type, String value) {
    final text = value.toLowerCase();
    final prefix = '${type.wireName}-';
    return text.startsWith(prefix) ? text : '$prefix$text';
  }

  if (draft.type == ManualRouteType.mixed) {
    for (final wire in mixedValues ?? draft.values) {
      final condition = parseMixedRouteCondition(wire);
      if (condition == null || condition.value.isEmpty) continue;
      final (:type, :value) = condition;
      final key = type.isGeo ? 'rule_set' : type.wireName;
      (groups[key] ??= []).add(type.isGeo ? geoTag(type, value) : value);
    }
  } else if (draft.type.isGeo) {
    groups['rule_set'] = [
      for (final value in draft.values)
        if (validGeoRuleTag(draft.type, value)) geoTag(draft.type, value),
    ];
  } else {
    groups[draft.type.wireName] = draft.values;
  }

  return [
    for (final MapEntry(:key, :value) in groups.entries)
      {
        key: value,
        'action': switch (draft.action) {
          ManualRouteAction.block => 'reject',
          ManualRouteAction.bypass => 'bypass',
          _ => 'route',
        },
        if (draft.action == ManualRouteAction.direct ||
            draft.action == ManualRouteAction.proxy)
          'outbound': draft.action.wireName,
        if (draft.invert) 'invert': true,
      },
  ];
}
