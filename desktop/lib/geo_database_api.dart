part of 'routing_api.dart';

typedef GeoUpdateSchedule = ({
  String mode,
  String time,
  int day,
  bool useProxy,
});

class DesktopGeoRuleSet {
  const DesktopGeoRuleSet._(
    this.assetId,
    this.tag,
    this.ruleIds,
    this.status,
    this.progress,
    this.updatedAt,
    this.error,
    this.references,
  );
  final int assetId, progress, updatedAt, references;
  final String tag, status, error;
  final List<int> ruleIds;
  bool get pending => status == 'syncing' || status == 'queued';
  bool get failed => status == 'failed' || status == 'stale';
}

class DesktopGeoAsset {
  const DesktopGeoAsset._({
    required this.id,
    required this.name,
    required this.type,
    required this.format,
    required this.source,
    required this.available,
    required this.syncStatus,
    required this.updatedAt,
    required this.schedule,
    required this.catchUp,
    required this.syncRules,
    required this.ruleSets,
    required this.nextSyncAt,
    required this.cachedUpdatedAt,
  });

  final int id;
  final String name, type, format, source, syncStatus;
  final bool available;
  final int updatedAt;
  final GeoUpdateSchedule? schedule;
  final bool? catchUp, syncRules;
  final int nextSyncAt, cachedUpdatedAt;
  final List<DesktopGeoRuleSet> ruleSets;
}

typedef GeoLookup = ({
  String target,
  bool isDomain,
  String dnsServer,
  List<String> resolvedIps,
  List<String> geoIpMatches,
  List<String> geoSiteMatches,
  List<GeoLookupAsset> assets,
  String? notice,
});

typedef GeoLookupAsset = ({
  String name,
  bool ready,
  DateTime? updatedAt,
  bool hasError,
});

typedef GeoSitePage = ({
  String tag,
  List<({String type, String value})> items,
  List<String> suggestions,
  int total,
  int limit,
  int offset,
  String? notice,
});

const geoLookupResolvers = [
  'cloudflare-doh',
  'google-doh',
  'aliyun-doh',
  'tencent-doh',
  'system',
];
final _geoDomain = RegExp(
  r'^(?:[a-z0-9_](?:[a-z0-9_-]{0,62})\.)*[a-z0-9_][a-z0-9_-]{0,62}\.?$',
  caseSensitive: false,
);
final _geoTag = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_@!.-]{0,159}$');
final _geoSecret = RegExp(
  r'://|\b(?:token|password|secret|api[_-]?key|uuid)\s*[=:]|\b(?:Bearer|Basic)\s+',
  caseSensitive: false,
);

bool validGeoLookupTarget(String input) {
  final text = input.trim();
  if (text.isEmpty || text.length > 254 || hasLibraryControlCharacters(text)) {
    return false;
  }
  final ip = text.startsWith('[') && text.endsWith(']')
      ? text.substring(1, text.length - 1)
      : text;
  return !ip.contains('%') &&
      (InternetAddress.tryParse(ip) != null || _geoDomain.hasMatch(text));
}

bool validGeoSiteTag(String tag) => _geoTag.hasMatch(tag.trim());

final _geoIpCode = RegExp(r'^[a-zA-Z0-9_-]{1,160}$');
final _geoTagQuery = RegExp(r'^[a-zA-Z0-9_@!.-]{0,160}$');

bool validGeoRuleTag(ManualRouteType type, String value) {
  final tag = value.trim();
  return switch (type) {
    ManualRouteType.geoIp => _geoIpCode.hasMatch(tag),
    ManualRouteType.geoSite => validGeoSiteTag(tag),
    _ => false,
  };
}

bool validGeoTagQuery(String value) => _geoTagQuery.hasMatch(value.trim());

typedef GeoRuleTags = ({List<String> tags, String? notice});

extension GeoDatabaseApi on RoutingApi {
  static ApiException get _invalid =>
      ApiException(strings.geoDatabaseInterfaceDoesNotMatch);

  Future<List<DesktopGeoAsset>> listGeoAssets() async {
    final data = await _geo(ManagementRoute.getRulesGeo);
    if (data is! List<Object?>) throw _invalid;
    final items = data.map(_parseGeoAsset).toList();
    if (items.map((item) => item.id).toSet().length != items.length) {
      throw _invalid;
    }
    return List.unmodifiable(items);
  }

  Future<void> syncGeoAssets({int? id, String? tag}) async {
    final result = id == null
        ? await _geo(ManagementRoute.postRulesGeoSync)
        : await _geo(
            ManagementRoute.postRulesGeoByIdSync,
            path: {'id': id},
            query: tag == null ? null : {'tag': tag},
          );
    if (result case {'success': true}) return;
    throw _invalid;
  }

  Future<GeoRuleTags> searchGeoRuleTags(
    ManualRouteType type,
    String query,
  ) async {
    final text = query.trim();
    if (!type.isGeo || !validGeoTagQuery(text)) {
      throw ApiException(strings.enterValidClassificationName);
    }
    final data = await _geo(
      ManagementRoute.getRulesGeoTags,
      query: {
        'type': type.wireName,
        'limit': '100',
        if (text.isNotEmpty) 'q': text,
      },
    );
    if (data
        case {
          'type': final String kind,
          'tags': final List<Object?> tags,
          'ready': final bool ready,
        }
        when kind == type.wireName) {
      final options = <String>[
        if (ready)
          for (final tag in tags.whereType<String>().take(100))
            if (validGeoRuleTag(type, tag)) tag.trim(),
      ];
      final notice = switch (data['message']) {
        'Loyalsoldier 优先；列表包含缺失分类的 SagerNet 回退项' =>
          strings.loyalsoldierPriorityListContainsMissingCategories,
        final String value
            when value.startsWith(
              strings.loyalsoldierClassificationHasBeenLoaded,
            ) =>
          strings.loyalsoldierClassificationHasBeenLoadedSagernet,
        _ => null,
      };
      final label = type == ManualRouteType.geoIp ? 'GeoIP' : 'GeoSite';
      return (
        tags: List<String>.unmodifiable(options.toSet()),
        notice: !ready
            ? strings.databaseNotInPlace(label.toString())
            : options.isEmpty
            ? [strings.noMatchingClassificationFound, ?notice].join('；')
            : notice,
      );
    }
    throw _invalid;
  }

  Future<DesktopGeoAsset> saveGeoUpdateSchedule(
    int id,
    GeoUpdateSchedule schedule, {
    bool applyToAll = false,
    bool? catchUp,
    bool? syncRules,
  }) async {
    if (!ruleSubscriptionSyncModes.contains(schedule.mode) ||
        validateRuleSubscriptionTime(schedule.time) != null ||
        validateRuleSubscriptionDay(schedule.mode, schedule.day) != null) {
      throw ApiException(strings.geoAutomaticUpdatePlanNotValid);
    }
    final result = await _geo(
      ManagementRoute.putRulesGeoById,
      path: {'id': id},
      body: {
        if (applyToAll) 'apply_to_all': true,
        'catch_up': ?catchUp,
        'sync_rules': ?syncRules,
        'use_proxy': schedule.useProxy,
        'sync_mode': schedule.mode,
        'sync_time': schedule.time,
        'sync_weekday': schedule.day,
        // The Go handler preserves the current URL when it isn't supplied.
      },
    );
    final row = _parseGeoAsset(result);
    if (row.id != id) throw _invalid;
    return row;
  }

  Future<GeoLookup> lookupGeo(String target, String dns) async {
    if (!validGeoLookupTarget(target) || !geoLookupResolvers.contains(dns)) {
      throw ApiException(strings.fillInDomainNameOrIp);
    }
    final data = await _geo(
      ManagementRoute.getRulesGeoLookup,
      query: {'target': target.trim(), 'dns_server': dns},
    );
    if (data
        case {
          'target': final String returned,
          'target_type': final String type,
          'resolved_ips': final List<Object?> ips,
          'geoip_matches': final List<Object?> geoIp,
          'geosite_matches': final List<Object?> geoSite,
          'geo_assets': final List<Object?> assets,
        }
        when validGeoLookupTarget(returned) &&
            (type == 'ip' || type == 'domain')) {
      return (
        target: returned,
        isDomain: type == 'domain',
        dnsServer: dns,
        resolvedIps: _geoStrings(
          ips,
          (ip) => InternetAddress.tryParse(ip) != null,
        ),
        geoIpMatches: _geoStrings(geoIp, _validGeoIpMatch),
        geoSiteMatches: List<String>.unmodifiable(
          geoSite.whereType<String>().map(_geoSiteMatch).nonNulls,
        ),
        assets: List<GeoLookupAsset>.unmodifiable(
          assets.map(_parseGeoLookupAsset),
        ),
        notice: switch (data['message']) {
          null || '' || '查询完成' => null,
          final String message when message.startsWith('使用 SagerNet 回退分类: ') =>
            strings.queryUsesSagernetRegressionClassification,
          _ => strings.someDatabaseQueriesNotCompletedCheck,
        },
      );
    }
    throw _invalid;
  }

  Future<GeoSitePage> lookupGeoSite(String tag, {int offset = 0}) async {
    if (!validGeoSiteTag(tag) || offset < 0) {
      throw ApiException(strings.fillInValidGeositeTag);
    }
    final result = await _geo(
      ManagementRoute.getRulesGeoDomains,
      query: {'tag': tag.trim(), 'limit': '100', 'offset': '$offset'},
    );
    if (result
        case {
          'tag': final String name,
          'items': final List<Object?> items,
          'suggestions': final List<Object?> suggestions,
          'total': final int total,
          'limit': final int limit,
          'offset': final int start,
          'ready': final bool ready,
        }
        when validGeoSiteTag(name) &&
            total >= 0 &&
            start >= 0 &&
            (total == 0 || start <= total) &&
            limit > 0 &&
            limit <= 500 &&
            items.length <= limit &&
            items.length <= total - (total == 0 ? 0 : start)) {
      return (
        tag: name,
        items: List<({String type, String value})>.unmodifiable(
          items.map(_parseGeoDomain),
        ),
        suggestions: _geoStrings(suggestions, validGeoSiteTag),
        total: total,
        limit: limit,
        offset: total == 0 ? 0 : start,
        notice: switch ((ready, result['message'])) {
          (false, _) => strings.geositeDatabaseNotReady,
          (_, '未找到精确 geosite tag') => strings.noPreciseGeositeTagFound,
          (_, 'Loyalsoldier 缺少该分类，已回退到 SagerNet 同名分类') =>
            strings.loyalsoldierLacksThisClassificationAndHas,
          _ => null,
        },
      );
    }
    throw _invalid;
  }

  Future<Object?> _geo(
    ManagementRoute route, {
    Map<String, Object> path = const {},
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) => _request(route.method, route.bind(path), query: query, body: body);

  static DesktopGeoAsset _parseGeoAsset(Object? data) {
    if (data
        case {
          'id': final int id,
          'name': final String name,
          'type': final String kind,
          'available': final bool available,
          'sync_status': final String status,
        }
        when id > 0) {
      final type = switch (kind) {
        'geoip' => 'GeoIP',
        'geosite' => 'GeoSite',
        _ => 'Geo',
      };
      final extension =
          _geoFileType(data['local_path']) ?? _geoFileType(data['url']);
      final format = switch (kind) {
        'geoip' || 'geosite' => extension == null ? kind : '$kind.$extension',
        _ => 'Geo',
      };
      return DesktopGeoAsset._(
        nextSyncAt: data['next_sync_at'] as int? ?? 0,
        cachedUpdatedAt: data['cached_updated_at'] as int? ?? 0,
        catchUp: data['catch_up'] as bool?,
        syncRules: data['sync_rules'] as bool?,
        ruleSets: [
          for (final row in data['rule_sets'] as List? ?? const [])
            if (row case {
              'tag': final String tag,
              'status': final String state,
            })
              DesktopGeoRuleSet._(
                id,
                tag,
                (row['rule_ids'] as List? ?? const [])
                    .whereType<int>()
                    .toList(),
                state,
                row['progress'] as int? ?? -1,
                row['updated_at'] as int? ?? 0,
                row['error'] as String? ?? '',
                row['references'] as int? ?? 0,
              ),
        ],
        id: id,
        name: libraryDisplayLabel(name, strings.geoDatabase(id.toString())),
        type: type,
        format: format,
        source: switch (data['source']) {
          'loyalsoldier' => 'Loyalsoldier',
          'sagernet' => 'SagerNet',
          _ => '—',
        },
        available: available,
        syncStatus:
            const {'idle', 'syncing', 'failed', 'updated'}.contains(status)
            ? status
            : '',
        updatedAt: switch (data['updated_at']) {
          final int value => value,
          _ => 0,
        },
        schedule: switch (data) {
          {
            'sync_mode': final String mode,
            'sync_time': final String time,
            'sync_weekday': final int day,
            'use_proxy': final bool proxy,
          }
              when ruleSubscriptionSyncModes.contains(mode) =>
            (
              mode: mode,
              time: _subscriptionTime.hasMatch(time) ? time : '',
              day: day,
              useProxy: proxy,
            ),
          _ => null,
        },
      );
    }
    throw _invalid;
  }

  static GeoLookupAsset _parseGeoLookupAsset(Object? data) {
    if (data case {
      'name': final String name,
      'ready': final bool ready,
      'updated_at': final int updated,
    }) {
      final timestamp = updated < 1000000000000 ? updated * 1000 : updated;
      return (
        name: libraryDisplayLabel(name, strings.geoDatabase2),
        ready: ready,
        updatedAt: timestamp > 0 && timestamp <= 8640000000000000
            ? DateTime.fromMillisecondsSinceEpoch(timestamp)
            : null,
        hasError: data['error'] is String && data['error'] != '',
      );
    }
    throw _invalid;
  }

  static ({String type, String value}) _parseGeoDomain(Object? data) {
    if (data case {'type': final String type, 'value': final String value}) {
      return (
        type:
            const {
              'domain',
              'domain_suffix',
              'domain_keyword',
              'domain_regex',
            }.contains(type)
            ? type
            : 'unknown',
        value: _safeGeoValue(value),
      );
    }
    throw _invalid;
  }

  static List<String> _geoStrings(
    List<Object?> data,
    bool Function(String) valid,
  ) => List.unmodifiable(data.whereType<String>().where(valid));

  static bool _validGeoIpMatch(String value) {
    final parts = value.split(' => ');
    return parts.length == 2 &&
        InternetAddress.tryParse(parts.first) != null &&
        parts.last.split(', ').every(validGeoSiteTag);
  }

  static String? _geoSiteMatch(String value) {
    // Go returns "tag (matched rule)", not just the tag.
    final match = value.indexOf(' (');
    if (match < 0) return validGeoSiteTag(value) ? value : null;
    final tag = value.substring(0, match);
    if (!validGeoSiteTag(tag) || !value.endsWith(')')) return null;
    return '$tag (${_safeGeoValue(value.substring(match + 2, value.length - 1))})';
  }

  static String _safeGeoValue(String value) =>
      value.length <= 1024 &&
          !_geoSecret.hasMatch(value) &&
          !hasLibraryControlCharacters(value)
      ? value
      : strings.contentsHidden;

  static String? _geoFileType(Object? value) {
    if (value is! String) return null;
    final path = value.split(RegExp(r'[?#]')).first;
    final suffix = path.split('.').last.toLowerCase();
    return const {'srs', 'dat', 'db', 'mmdb', 'metadb'}.contains(suffix)
        ? suffix
        : null;
  }
}
