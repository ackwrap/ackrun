import 'dart:convert';
import 'dart:io';

import 'management_routes.dart';
import 'reorder_ids.dart';
import 'workspace_request.dart';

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
    if (request == null) throw const DnsException('当前连接不支持 DNS 排序。');
    const changed = DnsException('DNS 顺序或固定项已变化，请刷新后重试。');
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
      throw const DnsException('未确认 DNS 排序结果，请刷新后核对。');
    }
    final result = await read();
    if (!sameIdOrder(next, result.map(idOf).toList())) throw changed;
    return result;
  }

  Future<DnsGlobalSettings> getGlobal() async => DnsGlobalSettings._fromJson(
    _object(await _call(ManagementRoute.getDnsGlobal)),
  );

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
      throw const DnsException('此 DNS 服务器不能在桌面端修改。');
    }
    // Tags are references in the DNS configuration; the server API does not
    // migrate rules, bootstrap resolvers or Final settings when a tag changes.
    tag = existing?.tag ?? tag.trim();
    if (tag.isEmpty ||
        tag.toLowerCase() == 'fakeip' ||
        !dnsEditableTypes.contains(type)) {
      throw const DnsException('请选择支持的类型并填写非保留的 Tag。');
    }
    final newAddress = type == 'local' ? null : replacementAddress?.trim();
    if (type != 'local' && (newAddress != null || existing == null)) {
      if (dnsServerAddressError(newAddress ?? '', type) case final message?) {
        throw DnsException(message);
      }
    }
    detour = detour.trim();
    if (detour == 'block' || detour == 'reject') {
      throw const DnsException('DNS 出站不能使用 block 或 reject。');
    }
    final resolver = addressResolver?.trim();
    if (resolver != null && resolver != existing?.addressResolver) {
      if (dnsAddressResolverError(resolver) case final message?) {
        throw DnsException(message);
      }
      if (resolver == tag) throw const DnsException('地址解析器不能引用本服务器。');
    }
    if ([addressStrategy, strategy].any(
      (value) =>
          value != null && value.isNotEmpty && !dnsStrategies.contains(value),
    )) {
      throw const DnsException('请选择支持的 DNS 策略。');
    }
    if (clientSubnet != null && dnsClientSubnetError(clientSubnet) != null) {
      throw const DnsException('Client Subnet 必须为有效的 IPv4 或 IPv6 CIDR。');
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
      throw const DnsException('此 DNS 服务器不能在桌面端删除。');
    }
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
      throw const DnsException('请检查精确域名与 IPv4/IPv6 地址。');
    }
    if (comment.trim().runes.length > 200) {
      throw const DnsException('备注不能超过 200 个字符。');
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
      throw const DnsException('此 DNS 规则不能在桌面端编辑。');
    }
    if (server.isFakeIp || !server.enabled || server.tag.isEmpty) {
      throw const DnsException('请选择已启用的非 FakeIP 服务器。');
    }
    if (matches.isEmpty) throw const DnsException('请添加至少一个匹配条件。');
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
      throw const DnsException('Rewrite TTL 须为 0–4294967295 的整数。');
    }
    if (clientSubnet != null && dnsClientSubnetError(clientSubnet) != null) {
      throw const DnsException('Client Subnet 必须为有效的 IPv4 或 IPv6 CIDR。');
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
      throw const DnsException('此 DNS 规则不能在桌面端删除。');
    }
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
      throw const DnsException('此 DNS 规则状态不能在桌面端修改。');
    }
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
      throw const DnsException('缓存容量必须为非负整数。');
    }
    if (clientSubnet != null && dnsClientSubnetError(clientSubnet) != null) {
      throw const DnsException('Client Subnet 必须为有效的 IPv4 或 IPv6 CIDR。');
    }
    // The endpoint replaces the setting set, not just the edited fields.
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
      throw const DnsException('未确认 DNS 请求结果，请检查连接和配置后刷新。');
    }
  }
}

class DnsException implements Exception {
  const DnsException(this.message);

  final String message;

  @override
  String toString() => message;
}

const _invalidResponse = DnsException('DNS 响应格式不符，请刷新核对结果。');

const dnsRemoteTypes = {'udp', 'tcp', 'tls', 'https', 'quic', 'h3'};
const dnsEditableTypes = {...dnsRemoteTypes, 'local'};
const dnsStrategies = ['prefer_ipv4', 'prefer_ipv6', 'ipv4_only', 'ipv6_only'];

Set<String> dnsFakeIpTags(Iterable<DnsServer> servers) => {
  'fakeip',
  for (final server in servers)
    if (server.isFakeIp) server.tag,
};

class DnsServer {
  DnsServer._fromJson(Map<String, Object?> data)
    : id = _id(data),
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
  String get clientSubnetLabel =>
      _clientSubnet.isEmpty ? '' : _prefixLabel(_clientSubnet);

  String get addressLabel {
    if (_address.trim().isEmpty) return type == 'local' ? '系统解析器' : '未设置地址';
    final uri = _serverUri(_address.trim());
    if (uri == null ||
        _hasCredentialsOrSuffix(uri) ||
        !const ['', '/', '/dns-query'].contains(uri.path)) {
      return '地址已隐藏';
    }
    // Never return the original URL, including its path.
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    return uri.hasPort ? '$host:${uri.port}' : host;
  }
}

class DnsHost {
  DnsHost._fromJson(Map<String, Object?> data)
    : id = _id(data),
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
  DnsRule._fromJson(Map<String, Object?> data)
    : id = _id(data),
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
  String get clientSubnetLabel =>
      _clientSubnet.isEmpty ? '' : _prefixLabel(_clientSubnet);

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
    if (conditions == null) return '无法读取匹配条件';
    if (conditions.isEmpty) return '无匹配条件';
    return conditions.entries
        .map((entry) {
          final key = dnsSafeLabel(entry.key) ?? '其他条件';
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
              : '$key: $display${values.length > 4 ? '（共 ${values.length} 项）' : ''}';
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
  String get clientSubnetLabel =>
      _prefixLabel(_values['client_subnet'] as String);
}

// These UI fields are labels, not URLs, credentials or raw diagnostics.
String? dnsSafeLabel(String value) =>
    _unsafeLabel.hasMatch(value) ? null : value;

String? dnsAddressResolverError(String value) =>
    dnsSafeLabel(value) == null || value.toLowerCase() == 'fakeip'
    ? '请填写 DNS Server 的 Tag，不能使用保留的 fakeip。'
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
    _validDomain(value.trim()) ? null : '请填写精确域名，不支持通配符；国际化域名使用 punycode。';

String? dnsClientSubnetError(String value) {
  final text = value.trim();
  return text.isEmpty || !_prefixLabel(text).startsWith('无效')
      ? null
      : '请输入有效的 IPv4 或 IPv6 CIDR，可留空。';
}

List<String> splitDnsHostAddresses(String value) => value
    .split(RegExp(r'[\n,，]+'))
    .map((part) => part.trim())
    .where((part) => part.isNotEmpty)
    .toSet()
    .toList(growable: false);

String? dnsHostAddressError(List<String> addresses) {
  if (addresses.isEmpty || addresses.length > 16) return '请填写 1–16 个 IP 地址。';
  if (addresses.any((address) => _tryIp(address.trim()) == null)) {
    return '请输入有效的 IPv4 或 IPv6，不含端口、网段或作用域。';
  }
  return null;
}

String? dnsServerAddressError(String address, String type) {
  final uri = _serverUri(address.trim());
  if (uri == null || _hasCredentialsOrSuffix(uri)) {
    return '请填写主机、IP 或对应协议的 URL，不含凭据、查询参数或片段。';
  }
  if (uri.hasScheme &&
      uri.scheme != type &&
      !(type == 'h3' && uri.scheme == 'https')) {
    return 'URL 协议与服务器类型不一致。';
  }
  if (uri.path.isNotEmpty &&
      (type != 'https' && type != 'h3' || !uri.hasScheme)) {
    return '仅 HTTPS/H3 的完整 URL 支持路径。';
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

String _prefixLabel(String value) {
  if (value.isEmpty) return '未设置';
  final parts = value.split('/');
  if (parts.length != 2) return '无效（已隐藏）';
  if (_tryIp(parts.first) case final ip?) {
    final length = int.tryParse(parts.last, radix: 10);
    if (length != null &&
        length >= 0 &&
        length <= (ip.type == InternetAddressType.IPv4 ? 32 : 128)) {
      return '${parts.first}/$length';
    }
  }
  return '无效（已隐藏）';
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
