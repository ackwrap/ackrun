import 'dart:convert';
import 'dart:io';

import 'management_routes.dart';
import 'reorder_ids.dart';
import 'workspace_request.dart';
import 'l10n/desktop_language.dart';

part 'dns_rule_matches.dart';

class DnsApi {
  DnsApi(this._request, {this._management});

  final WorkspaceRequest _request;
  final WorkspaceManagementCall? _management;

  bool get canReorder => _management != null;

  Future<List<DnsServer>> listServers() =>
      _list(ManagementRoute.getDnsServers, DnsServer._fromJson);

  Future<List<DnsHost>> listHosts() =>
      _list(ManagementRoute.getDnsHosts, DnsHost._fromJson);

  Future<List<DnsRule>> listRules() =>
      _list(ManagementRoute.getDnsRules, DnsRule._fromJson);

  Future<List<String>> listDetours() async {
    final data = await _call(ManagementRoute.getCollections);
    if (data == null) return const [];
    if (data is! List<Object?>) throw _invalidResponse;
    return [
      for (final item in data)
        if (item case {'enabled': true, 'name': final String name}
            when name.isNotEmpty &&
                name.trim() == name &&
                dnsSafeLabel(name) != null &&
                name != 'block' &&
                name != 'reject')
          name,
    ];
  }

  Future<List<DnsServer>> reorderServers(
    List<DnsServer> snapshot,
    List<int> requested,
  ) => _reorder(
    ManagementRoute.postDnsServersReorder,
    snapshot.map((row) => row.id).toList(),
    requested,
    read: listServers,
    idOf: (server) => server.id,
    locked: (items) => {
      for (final server in items)
        if (server.isFakeIp) server.id,
    },
  );

  Future<List<DnsRule>> reorderRules(
    List<DnsRule> snapshot,
    List<int> requested,
  ) async {
    // A legacy rule may reference a nonstandard tag for a FakeIP server.
    final fakeTags = dnsFakeIpTags(await listServers());
    return _reorder(
      ManagementRoute.postDnsRulesReorder,
      snapshot.map((row) => row.id).toList(),
      requested,
      read: listRules,
      idOf: (rule) => rule.id,
      locked: (items) => {
        for (final rule in items)
          if (rule.hasLegacyOutbound || fakeTags.contains(rule.server)) rule.id,
      },
    );
  }

  Future<List<T>> _reorder<T>(
    ManagementRoute route,
    List<int> snapshot,
    List<int> requested, {
    required Future<List<T>> Function() read,
    required int Function(T) idOf,
    required Set<int> Function(List<T>) locked,
  }) async {
    final next = List<int>.of(requested);
    final request = _management;
    if (request == null) {
      throw DnsException(strings.currentConnectionDoesNotSupportDns);
    }
    final changed = DnsException(strings.dnsOrderOrFixedEntryHas);
    final current = await read();
    final currentIds = current.map(idOf).toList();
    if (!sameIdOrder(snapshot, currentIds) ||
        !isReorderOf(currentIds, next, locked(current))) {
      throw changed;
    }
    if (sameIdOrder(currentIds, next)) return current;
    try {
      // Unlike route rule ordering, both DNS handlers bind a bare JSON array.
      _requireSuccess(await request(route, body: next));
    } catch (_) {
      throw DnsException(strings.noDnsSortingResultsConfirmedRefresh);
    }
    final result = await read();
    if (!sameIdOrder(next, result.map(idOf).toList())) throw changed;
    return result;
  }

  Future<DnsGlobalSettings> getGlobal() async => DnsGlobalSettings._fromJson(
    _object(await _call(ManagementRoute.getDnsGlobal)),
  );

  // A toggle also writes the hidden options or conditions from the list.
  Future<void> _requireCurrent(
    ManagementRoute route,
    Map<String, Object?> original,
  ) async {
    final rows = await _list(route, _dnsSnapshot);
    final latest = rows
        .where((row) => row['id'] == original['id'])
        .singleOrNull;
    if (latest == null ||
        latest.length != original.length ||
        original.entries.any((e) => latest[e.key] != e.value)) {
      throw DnsException(strings.backendSettingsHaveChangedButNot);
    }
  }

  Future<void> saveServer({
    DnsServer? existing,
    required String tag,
    required String type,
    required bool enabled,
    required String detour,
    String? replacementAddress,
    String? addressResolver,
    String? addressStrategy,
    String? strategy,
    String? clientSubnet,
  }) async {
    if (existing != null && (!existing.isEditable || type != existing.type)) {
      throw DnsException(strings.thisDnsServerCannotBeModified);
    }
    // Tags are references in the DNS configuration; the server API does not
    // migrate rules, bootstrap resolvers or Final settings when a tag changes.
    tag = existing?.tag ?? tag.trim();
    if (tag.isEmpty ||
        tag.toLowerCase() == 'fakeip' ||
        !dnsEditableTypes.contains(type)) {
      throw DnsException(strings.selectTypeOfSupportAndFill);
    }
    final newAddress = type == 'local' ? null : replacementAddress?.trim();
    if (type != 'local' && (newAddress != null || existing == null)) {
      if (dnsServerAddressError(newAddress ?? '', type) case final message?) {
        throw DnsException(message);
      }
    }
    detour = detour.trim();
    if (detour == 'block' || detour == 'reject') {
      throw DnsException(strings.dnsOutstationCannotUseBlockOr);
    }
    final resolver = addressResolver?.trim();
    if (resolver != null && resolver != existing?.addressResolver) {
      if (dnsAddressResolverError(resolver) case final message?) {
        throw DnsException(message);
      }
      if (resolver == tag) {
        throw DnsException(strings.selfReferencingAddressResolver);
      }
    }
    if ([addressStrategy, strategy].any(
      (value) =>
          value != null && value.isNotEmpty && !dnsStrategies.contains(value),
    )) {
      throw DnsException(strings.selectSupportedDnsPolicy);
    }
    if (clientSubnet != null && dnsClientSubnetError(clientSubnet) != null) {
      throw DnsException(strings.clietSubnetMustBeValidIpv4);
    }
    final body = <String, Object?>{
      'tag': tag,
      'server_type': type,
      'enabled': enabled,
      'address': newAddress ?? existing?._address ?? '',
      'detour': detour,
      'address_resolver': resolver ?? existing?.addressResolver ?? '',
      'address_strategy': addressStrategy ?? existing?._addressStrategy ?? '',
      'strategy': strategy ?? existing?._strategy ?? '',
      'client_subnet': clientSubnet?.trim() ?? existing?._clientSubnet ?? '',
      'options': existing?._options ?? const <String, Object?>{},
    };
    if (existing != null) {
      await _requireCurrent(ManagementRoute.getDnsServers, existing._snapshot);
    }
    final result = await _call(
      existing == null
          ? ManagementRoute.postDnsServers
          : ManagementRoute.putDnsServersById,
      id: existing?.id,
      body: body,
    );
    if (existing == null) {
      DnsServer._fromJson(_object(result));
    } else {
      _requireSuccess(result);
    }
  }

  Future<void> deleteServer(DnsServer server) async {
    if (!server.isEditable) {
      throw DnsException(strings.thisDnsServerCannotBeDeleted);
    }
    await _requireCurrent(ManagementRoute.getDnsServers, server._snapshot);
    _requireSuccess(
      await _call(ManagementRoute.deleteDnsServersById, id: server.id),
    );
  }

  Future<void> saveHost({
    DnsHost? existing,
    required String domain,
    required List<String> addresses,
    required bool enabled,
    required String comment,
  }) async {
    if (!_validDomain(domain.trim()) ||
        dnsHostAddressError(addresses) != null) {
      throw DnsException(strings.checkExactDomainNameAndIpv4);
    }
    if (comment.trim().runes.length > 200) {
      throw DnsException(strings.remarksCannotExceed200Characters);
    }
    if (existing != null) {
      await _requireCurrent(ManagementRoute.getDnsHosts, existing._snapshot);
    }
    DnsHost._fromJson(
      _object(
        await _call(
          existing == null
              ? ManagementRoute.postDnsHosts
              : ManagementRoute.putDnsHostsById,
          id: existing?.id,
          body: {
            'domain': domain.trim(),
            'addresses': addresses,
            'enabled': enabled,
            'comment': comment.trim(),
          },
        ),
      ),
    );
  }

  Future<void> deleteHost(DnsHost host) async {
    await _requireCurrent(ManagementRoute.getDnsHosts, host._snapshot);
    _requireSuccess(
      await _call(ManagementRoute.deleteDnsHostsById, id: host.id),
    );
  }

  Future<void> saveRule({
    DnsRule? existing,
    required int newPriority,
    required DnsServer server,
    required Map<String, List<String>> matches,
    required bool enabled,
    required bool disableCache,
    int? rewriteTtl,
    String? clientSubnet,
  }) async {
    final original = existing?.editableMatches;
    if (existing != null && original == null) {
      throw DnsException(strings.thisDnsRuleCannotBeEdited);
    }
    if (server.isFakeIp || !server.enabled || server.tag.isEmpty) {
      throw DnsException(strings.selectNonFakeipServerThatHas);
    }
    if (matches.isEmpty) throw DnsException(strings.addAtLeastOneConditionFor);
    final conditions = <String, Object?>{};
    for (final MapEntry(key: condition, value: values) in matches.entries) {
      if (dnsRuleValuesError(condition, values) case final message?) {
        throw DnsException(message);
      }
      final previous = original?[condition];
      conditions[condition] =
          previous != null &&
              previous.length == values.length &&
              previous.indexed.every((entry) => values[entry.$1] == entry.$2)
          ? existing!._conditions![condition]
          : _encodeDnsRuleValues(condition, values);
    }
    if (rewriteTtl != null && (rewriteTtl < 0 || rewriteTtl > 0xffffffff)) {
      throw DnsException(strings.rewriteTtlShallBeIntegerOf);
    }
    if (clientSubnet != null && dnsClientSubnetError(clientSubnet) != null) {
      throw DnsException(strings.clietSubnetMustBeValidIpv4);
    }
    if (existing != null) {
      await _requireCurrent(ManagementRoute.getDnsRules, existing._snapshot);
    }
    final result = await _call(
      existing == null
          ? ManagementRoute.postDnsRules
          : ManagementRoute.putDnsRulesById,
      id: existing?.id,
      body: {
        'enabled': enabled,
        'priority': existing?.priority ?? newPriority,
        'rule_type': existing?._ruleType ?? 'default',
        'conditions': conditions,
        'server': server.tag,
        'disable_cache': disableCache,
        'rewrite_ttl': rewriteTtl ?? existing?.rewriteTtl ?? 0,
        'client_subnet': clientSubnet?.trim() ?? existing?._clientSubnet ?? '',
      },
    );
    if (existing == null) {
      DnsRule._fromJson(_object(result));
    } else {
      _requireSuccess(result);
    }
  }

  Future<void> deleteRule(DnsRule rule) async {
    if (rule.editableMatches == null) {
      throw DnsException(strings.thisDnsRuleCannotBeDeleted);
    }
    await _requireCurrent(ManagementRoute.getDnsRules, rule._snapshot);
    _requireSuccess(
      await _call(ManagementRoute.deleteDnsRulesById, id: rule.id),
    );
  }

  Future<void> setRuleEnabled(
    DnsRule rule,
    DnsServer server,
    bool enabled,
  ) async {
    if (rule.editableMatches == null ||
        server.isFakeIp ||
        !server.enabled ||
        server.tag != rule.server) {
      throw DnsException(strings.thisDnsRuleStateCannotBe);
    }
    await _requireCurrent(ManagementRoute.getDnsRules, rule._snapshot);
    _requireSuccess(
      await _call(
        ManagementRoute.putDnsRulesById,
        id: rule.id,
        body: {
          'enabled': enabled,
          'priority': rule.priority,
          'rule_type': rule._ruleType,
          'conditions': rule._conditions,
          'server': rule.server,
          'disable_cache': rule.disableCache,
          'rewrite_ttl': rule.rewriteTtl,
          'client_subnet': rule._clientSubnet,
        },
      ),
    );
  }

  Future<void> saveGlobal(
    DnsGlobalSettings current, {
    required bool enabled,
    required String finalServer,
    required String proxyFinalServer,
    required String strategy,
    required bool fakeIpEnabled,
    bool? disableCache,
    bool? disableExpire,
    bool? independentCache,
    bool? reverseMapping,
    int? cacheCapacity,
    String? clientSubnet,
  }) async {
    if (cacheCapacity != null && cacheCapacity < 0) {
      throw DnsException(strings.cacheCapacityMustBeNonNegative);
    }
    if (clientSubnet != null && dnsClientSubnetError(clientSubnet) != null) {
      throw DnsException(strings.clietSubnetMustBeValidIpv4);
    }
    // Both cards replace the entire document, including the other card's
    // fields and the FakeIP ranges that the desktop form doesn't edit.
    final latest = await getGlobal();
    if (current._values.entries.any((e) => latest._values[e.key] != e.value)) {
      throw DnsException(strings.backendSettingsHaveChangedButNot);
    }
    final body = Map<String, Object?>.of(current._values)
      ..remove('independent_cache_supported')
      ..addAll({
        'enabled': enabled,
        'final': finalServer,
        'proxy_final': proxyFinalServer,
        'strategy': strategy,
        'fakeip_enabled': fakeIpEnabled,
        'disable_cache': ?disableCache,
        'disable_expire': ?disableExpire,
        if (current.independentCacheSupported)
          'independent_cache': ?independentCache,
        if (fakeIpEnabled) 'reverse_mapping': ?reverseMapping,
        'cache_capacity': ?cacheCapacity,
        'client_subnet': ?clientSubnet?.trim(),
      });
    _requireSuccess(await _call(ManagementRoute.putDnsGlobal, body: body));
  }

  Future<List<T>> _list<T>(
    ManagementRoute route,
    T Function(Map<String, Object?>) parse,
  ) async {
    final data = await _call(route);
    // Empty Go slices for servers and rules are returned as JSON null.
    if (data == null && route != ManagementRoute.getDnsHosts) {
      return List<T>.empty();
    }
    if (data is! List<Object?>) throw _invalidResponse;
    return List<T>.unmodifiable(data.map((item) => parse(_object(item))));
  }

  Future<Object?> _call(
    ManagementRoute route, {
    int? id,
    Map<String, Object?>? body,
  }) async {
    try {
      return await _request(
        route.method,
        route.bind({if (id != null) 'id': '$id'}),
        body: body,
      );
    } catch (_) {
      // Do not retain/format transport or server error bodies or their causes.
      throw DnsException(strings.dnsRequestResultsNotConfirmedCheck);
    }
  }
}

class DnsException implements Exception {
  const DnsException(this.message);

  final String message;

  @override
  String toString() => message;
}

DnsException get _invalidResponse =>
    DnsException(strings.dnsResponseFormatDoesNotMatch);

const dnsRemoteTypes = {'udp', 'tcp', 'tls', 'https', 'quic', 'h3'};
const dnsEditableTypes = {...dnsRemoteTypes, 'local'};
const dnsStrategies = ['prefer_ipv4', 'prefer_ipv6', 'ipv4_only', 'ipv6_only'];

Set<String> dnsFakeIpTags(Iterable<DnsServer> servers) => {
  'fakeip',
  for (final server in servers)
    if (server.isFakeIp) server.tag,
};

// All fields except the Hosts address list are scalar on the wire.
Map<String, Object?> _dnsSnapshot(Map<String, Object?> data) => {
  ...data,
  if (data.containsKey('addresses')) 'addresses': jsonEncode(data['addresses']),
};

class DnsServer {
  DnsServer._fromJson(Map<String, Object?> data)
    : _snapshot = _dnsSnapshot(data),
      id = _id(data),
      tag = _field<String>(data, 'tag'),
      type = _field<String>(data, 'server_type'),
      enabled = _field<bool>(data, 'enabled'),
      detour = _field<String>(data, 'detour'),
      addressResolver = _field<String>(data, 'address_resolver'),
      _address = _field<String>(data, 'address'),
      _addressStrategy = _field<String>(data, 'address_strategy'),
      _strategy = _field<String>(data, 'strategy'),
      _clientSubnet = _field<String>(data, 'client_subnet'),
      _options = _decodeObject(data['options_json'], allowEmpty: true);

  final Map<String, Object?> _snapshot;
  final int id;
  final String tag, type, detour, addressResolver;
  final bool enabled;
  final String _address, _addressStrategy, _strategy, _clientSubnet;
  final Map<String, Object?>? _options;

  bool get isFakeIp => type == 'fakeip' || tag.toLowerCase() == 'fakeip';
  bool get isEditable =>
      !isFakeIp && dnsEditableTypes.contains(type) && _options != null;

  String? get addressStrategy =>
      _addressStrategy.isEmpty || dnsStrategies.contains(_addressStrategy)
      ? _addressStrategy
      : null;
  String? get strategy =>
      _strategy.isEmpty || dnsStrategies.contains(_strategy) ? _strategy : null;
  String? get clientSubnet => _readPrefix(_clientSubnet);
  String get clientSubnetLabel => clientSubnet ?? strings.invalidHidden;

  String get addressLabel {
    if (_address.trim().isEmpty) {
      return type == 'local' ? strings.systemParser : strings.noAddressSet;
    }
    final uri = _serverUri(_address.trim());
    if (uri == null ||
        _hasCredentialsOrSuffix(uri) ||
        !const ['', '/', '/dns-query'].contains(uri.path)) {
      return strings.addressHidden;
    }
    // Never return the original URL, including its path.
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    return uri.hasPort ? '$host:${uri.port}' : host;
  }
}

class DnsHost {
  final Map<String, Object?> _snapshot;

  DnsHost._fromJson(Map<String, Object?> data)
    : _snapshot = _dnsSnapshot(data),
      id = _id(data),
      domain = _field<String>(data, 'domain'),
      enabled = _field<bool>(data, 'enabled'),
      comment = _field<String>(data, 'comment'),
      addresses = List<String>.unmodifiable(
        _field<List<Object?>>(data, 'addresses').map((address) {
          if (address is String && _tryIp(address) != null) return address;
          throw _invalidResponse;
        }),
      ) {
    if (!_validDomain(domain)) throw _invalidResponse;
  }

  final int id;
  final String domain, comment;
  final bool enabled;
  final List<String> addresses;
}

class DnsRule {
  final Map<String, Object?> _snapshot;

  DnsRule._fromJson(Map<String, Object?> data)
    : _snapshot = _dnsSnapshot(data),
      id = _id(data),
      priority = _field<int>(data, 'priority'),
      enabled = _field<bool>(data, 'enabled'),
      _ruleType = _field<String>(data, 'rule_type'),
      server = _field<String>(data, 'server'),
      disableCache = _field<bool>(data, 'disable_cache'),
      rewriteTtl = _field<int>(data, 'rewrite_ttl'),
      _clientSubnet = _field<String>(data, 'client_subnet'),
      _conditions = _decodeObject(data['conditions_json']);

  final int id, priority, rewriteTtl;
  final String server;
  final bool enabled, disableCache;
  final String _ruleType, _clientSubnet;
  final Map<String, Object?>? _conditions;

  bool get hasLegacyOutbound => _conditions?.containsKey('outbound') ?? false;
  String? get clientSubnet => _readPrefix(_clientSubnet);
  String get clientSubnetLabel => clientSubnet ?? strings.invalidHidden;

  late final Map<String, List<String>>? editableMatches =
      _readEditableMatches();

  Map<String, List<String>>? _readEditableMatches() {
    final conditions = _conditions;
    if (conditions == null ||
        conditions.isEmpty ||
        (_ruleType != 'default' && _ruleType.isNotEmpty) ||
        server.toLowerCase() == 'fakeip') {
      return null;
    }
    final matches = <String, List<String>>{};
    for (final MapEntry(key: condition, value: raw) in conditions.entries) {
      final values = _decodeDnsRuleValues(condition, raw);
      // Do not turn a partial or unrecognised rule into a different rule
      // when a user only wanted to change its server or TTL.
      if (values == null) return null;
      matches[condition] = List.unmodifiable(values);
    }
    return Map.unmodifiable(matches);
  }

  ({String condition, List<String> values})? get domainMatch {
    if (editableMatches case final matches? when matches.length == 1) {
      final match = matches.entries.single;
      if (dnsDomainConditions.containsKey(match.key)) {
        return (condition: match.key, values: match.value);
      }
    }
    return null;
  }

  String get conditionsLabel {
    final conditions = _conditions;
    if (conditions == null) return strings.couldNotReadMatchingConditions;
    if (conditions.isEmpty) return strings.noMatch;
    return conditions.entries
        .map((entry) {
          final key = dnsSafeLabel(entry.key) ?? strings.otherConditions;
          final values = switch (entry.value) {
            final List<Object?> list => list,
            final String value => [value],
            final int value => [value],
            _ => const <Object?>[],
          };
          final safeValues = values
              .take(4)
              .map(
                (value) => switch (value) {
                  final String text when _ruleToken.hasMatch(text) => text,
                  final int number => '$number',
                  _ => '…',
                },
              )
              .toList();
          final display = entry.value is List
              ? jsonEncode(safeValues)
              : safeValues.firstOrNull ?? '';
          return values.isEmpty
              ? key
              : '$key: $display${values.length > 4 ? strings.total(values.length.toString()) : ''}';
        })
        .join(', ');
  }
}

class DnsGlobalSettings {
  DnsGlobalSettings._fromJson(Map<String, Object?> data)
    : _values = Map.unmodifiable({
        for (final field in [
          'enabled',
          'disable_cache',
          'disable_expire',
          'independent_cache',
          'independent_cache_supported',
          'reverse_mapping',
          'fakeip_enabled',
        ])
          field: _field<bool>(data, field),
        for (final field in [
          'final',
          'proxy_final',
          'strategy',
          'client_subnet',
          'fakeip_inet4_range',
          'fakeip_inet6_range',
        ])
          field: _field<String>(data, field),
        'cache_capacity': _field<int>(data, 'cache_capacity'),
      });

  final Map<String, Object?> _values;

  bool get enabled => _values['enabled'] as bool;
  String get finalServer => _values['final'] as String;
  String get proxyFinalServer => _values['proxy_final'] as String;
  String get strategy => _values['strategy'] as String;
  int get cacheCapacity => _values['cache_capacity'] as int;
  bool get disableCache => _values['disable_cache'] as bool;
  bool get disableExpire => _values['disable_expire'] as bool;
  bool get independentCache => _values['independent_cache'] as bool;
  bool get independentCacheSupported =>
      _values['independent_cache_supported'] as bool;
  bool get reverseMapping => _values['reverse_mapping'] as bool;
  bool get fakeIpEnabled => _values['fakeip_enabled'] as bool;
  String get fakeIpV4Label =>
      _prefixLabel(_values['fakeip_inet4_range'] as String);
  String get fakeIpV6Label =>
      _prefixLabel(_values['fakeip_inet6_range'] as String);
  String? get clientSubnet => _readPrefix(_values['client_subnet'] as String);
}

// These UI fields are labels, not URLs, credentials or raw diagnostics.
String? dnsSafeLabel(String value) =>
    _unsafeLabel.hasMatch(value) ? null : value;

String? dnsAddressResolverError(String value) =>
    dnsSafeLabel(value) == null || value.toLowerCase() == 'fakeip'
    ? strings.fillInDnsServerTagWhich
    : null;

final _unsafeLabel = RegExp(r'[:/@?\\#=&\x00-\x1f\x7f]');
final _ruleToken = RegExp(r'^[a-zA-Z0-9_.!+-]{1,253}$');
final _domainLabel = RegExp(r'^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$');
final _scheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://');

bool _validDomain(String value) {
  final text = value.endsWith('.')
      ? value.substring(0, value.length - 1)
      : value;
  return text.isNotEmpty &&
      text.length <= 253 &&
      text.split('.').every(_domainLabel.hasMatch);
}

String? dnsHostDomainError(String value) =>
    _validDomain(value.trim()) ? null : strings.fillInPreciseDomainNameAnd;

String? dnsClientSubnetError(String value) =>
    _readPrefix(value.trim()) == null ? strings.enterValidIpv4OrIpv6Cidr : null;

List<String> splitDnsHostAddresses(String value) => value
    .split(RegExp(r'[\n,，]+'))
    .map((part) => part.trim())
    .where((part) => part.isNotEmpty)
    .toSet()
    .toList(growable: false);

String? dnsHostAddressError(List<String> addresses) {
  if (addresses.isEmpty || addresses.length > 16) {
    return strings.fillIn116IpAddresses;
  }
  if (addresses.any((address) => _tryIp(address.trim()) == null)) {
    return strings.enterValidIpv4OrIpv6Without;
  }
  return null;
}

String? dnsServerAddressError(String address, String type) {
  final uri = _serverUri(address.trim());
  if (uri == null || _hasCredentialsOrSuffix(uri)) {
    return strings.fillInHostIpOrUrl;
  }
  if (uri.hasScheme &&
      uri.scheme != type &&
      !(type == 'h3' && uri.scheme == 'https')) {
    return strings.urlProtocolDoesNotMatchServer;
  }
  if (uri.path.isNotEmpty &&
      (type != 'https' && type != 'h3' || !uri.hasScheme)) {
    return strings.onlyFullUrlSupportPathFor;
  }
  return null;
}

Uri? _serverUri(String text) {
  if (text.isEmpty || RegExp(r'[\s\\@]').hasMatch(text)) return null;
  if (_tryIp(text) case final ip? when ip.type == InternetAddressType.IPv6) {
    return Uri.tryParse('//[$text]');
  }
  final uri = Uri.tryParse(_scheme.hasMatch(text) ? text : '//$text');
  if (uri == null ||
      !uri.hasAuthority ||
      (_tryIp(uri.host) == null && !_validDomain(uri.host)) ||
      (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
    return null;
  }
  return uri;
}

bool _hasCredentialsOrSuffix(Uri uri) =>
    uri.authority.contains('@') || uri.hasQuery || uri.hasFragment;

InternetAddress? _tryIp(String text) =>
    text.contains('%') ? null : InternetAddress.tryParse(text);

String _prefixLabel(String value) => switch (_readPrefix(value)) {
  null => strings.invalidHidden,
  '' => strings.unset,
  final label => label,
};

// Return a safe CIDR or an empty value. Null marks a hidden, invalid prefix.
String? _readPrefix(String value) {
  if (value.isEmpty) return '';
  final parts = value.split('/');
  if (parts.length != 2) return null;
  if (_tryIp(parts.first) case final ip?) {
    final length = int.tryParse(parts.last, radix: 10);
    if (length != null &&
        length >= 0 &&
        length <= (ip.type == InternetAddressType.IPv4 ? 32 : 128)) {
      return '${parts.first}/$length';
    }
  }
  return null;
}

Map<String, Object?> _object(Object? value) {
  if (value is Map<String, Object?>) return value;
  throw _invalidResponse;
}

T _field<T>(Map<String, Object?> data, String name) {
  final value = data[name];
  if (value is T) return value;
  throw _invalidResponse;
}

int _id(Map<String, Object?> data) {
  final id = _field<int>(data, 'id');
  if (id > 0) return id;
  throw _invalidResponse;
}

Map<String, Object?>? _decodeObject(Object? text, {bool allowEmpty = false}) {
  if (text is! String) return null;
  if (allowEmpty && text.trim().isEmpty) return const {};
  try {
    final data = jsonDecode(text);
    if (allowEmpty && data == null) return const {};
    return data is Map<String, Object?> ? data : null;
  } on FormatException {
    return null;
  }
}

void _requireSuccess(Object? data) {
  if (data case {'success': true}) return;
  throw _invalidResponse;
}
