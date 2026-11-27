part of 'desktop_settings_api.dart';

typedef ConnectivityTarget = ({
  int id,
  String name,
  String url,
  bool enabled,
  bool builtin,
});
typedef ConnectivitySettings = ({
  String url,
  int interval,
  List<ConnectivityTarget> targets,
});

typedef GeoProviderSettings = ({
  String name,
  String template,
  String url,
  String ipParameter,
  Map<String, String> mapping,
  bool enabled,
  bool isDefault,
});
typedef GeoProvider = ({int id, bool builtin, GeoProviderSettings settings});
typedef GeoProviderTemplate = ({String key, String name});
typedef GeoProviderCatalog = ({
  List<GeoProvider> providers,
  List<GeoProviderTemplate> templates,
});

enum GeoDataSource {
  sagernet,
  loyalsoldier;

  const GeoDataSource();

  String get label => switch (this) {
    sagernet => strings.sagernetDefault,
    loyalsoldier => 'Loyalsoldier',
  };
}

typedef CoreAndGeoSettings = ({bool autoStart, GeoDataSource source});

extension SettingsResourcesApi on DesktopSettingsApi {
  static const _connectivity = ['settings', 'connectivity'];
  static const _targets = ['settings', 'connectivity-targets'];
  static const _providers = ['settings', 'geoip-providers'];
  static const _general = ['settings', 'general'];
  static ApiException get _invalid => DesktopSettingsApi._invalid;

  Future<ConnectivitySettings> getConnectivitySettings() async {
    final (settings, targets) = await (
      _request('GET', _connectivity),
      _request('GET', _targets),
    ).wait;
    if (settings case {
      'test_url': final String url,
      'interval_seconds': final int interval,
    } when interval >= 60 && interval <= 3600 && targets is List<Object?>) {
      final items = List<ConnectivityTarget>.unmodifiable(
        targets.map(_parseTarget),
      );
      _requireDistinct(items.map((item) => item.id));
      return (url: url, interval: interval, targets: items);
    }
    throw _invalid;
  }

  Future<void> setConnectivitySettings(String url, int interval) async {
    if (!validSettingsUrl(url) || interval < 60 || interval > 3600) {
      throw ApiException(strings.connectivitySpeedMeasurementSettingsNotValid);
    }
    _requireSuccess(
      await _request(
        'PUT',
        _connectivity,
        body: {'test_url': url, 'interval_seconds': interval},
      ),
    );
  }

  Future<void> putConnectivityTarget({
    int? id,
    required String name,
    required String url,
    required bool enabled,
  }) async {
    _parseTarget(
      await _request(
        id == null ? 'POST' : 'PUT',
        [..._targets, if (id != null) '$id'],
        body: {'name': name, 'url': url, 'enabled': enabled},
      ),
    );
  }

  Future<void> deleteConnectivityTarget(int id) async =>
      _requireSuccess(await _request('DELETE', [..._targets, '$id']));

  Future<GeoProviderCatalog> getGeoProviders() async {
    final body = await _request('GET', _providers);
    if (body case {
      'items': final List<Object?> items,
      'templates': final List<Object?> source,
    }) {
      final providers = List<GeoProvider>.unmodifiable(
        items.map(_parseProvider),
      );
      final templates = List<GeoProviderTemplate>.unmodifiable(
        source.map((data) {
          if (data case {
            'key': final String key,
            'name': final String name,
          } when key.isNotEmpty && name.isNotEmpty) {
            return (key: key, name: name);
          }
          throw _invalid;
        }),
      );
      _requireDistinct(providers.map((item) => item.id));
      _requireDistinct(templates.map((template) => template.key));
      return (providers: providers, templates: templates);
    }
    throw _invalid;
  }

  Future<void> putGeoProvider(GeoProviderSettings value, {int? id}) async {
    _parseProvider(
      await _request(
        id == null ? 'POST' : 'PUT',
        [..._providers, if (id != null) '$id'],
        body: {
          'name': value.name,
          'template': value.template,
          'url': value.url,
          'ip_parameter': value.ipParameter,
          'mapping': value.mapping,
          'enabled': value.enabled,
          'is_default': value.isDefault,
        },
      ),
    );
  }

  Future<void> deleteGeoProvider(int id) async =>
      _requireSuccess(await _request('DELETE', [..._providers, '$id']));

  Future<CoreAndGeoSettings> getCoreAndGeoSettings() async {
    final body = await _request('GET', _general);
    if (body case {
      'auto_start_core': final bool autoStart,
      'geo_source': final String source,
    }) {
      final kind = GeoDataSource.values.where((item) => item.name == source);
      if (kind.isNotEmpty) return (autoStart: autoStart, source: kind.first);
    }
    throw _invalid;
  }

  Future<void> setAutoStartCore(bool enabled) async => _requireSuccess(
    await _request('PUT', _general, body: {'auto_start_core': enabled}),
  );

  Future<void> setGeoDataSource(GeoDataSource source) async => _requireSuccess(
    await _request('PUT', _general, body: {'geo_source': source.name}),
  );

  static ConnectivityTarget _parseTarget(Object? data) {
    if (data case {
      'id': final int id,
      'name': final String name,
      'url': final String url,
      'enabled': final bool enabled,
      'builtin': final bool builtin,
    } when id > 0 && name.isNotEmpty && url.isNotEmpty) {
      return (id: id, name: name, url: url, enabled: enabled, builtin: builtin);
    }
    throw _invalid;
  }

  static GeoProvider _parseProvider(Object? data) {
    if (data case {
      'id': final int id,
      'name': final String name,
      'template': final String template,
      'mapping': final Map<Object?, Object?> fields,
      'enabled': final bool enabled,
      'is_default': final bool isDefault,
      'builtin': final bool builtin,
    } when id > 0 && name.isNotEmpty && template.isNotEmpty) {
      String optional(String key) => switch (data[key]) {
        null => '',
        final String value => value,
        _ => throw _invalid,
      };
      final mapping = <String, String>{};
      for (final entry in fields.entries) {
        if (entry case MapEntry(
          key: final String key,
          value: final String value,
        )) {
          mapping[key] = value;
        } else {
          throw _invalid;
        }
      }
      return (
        id: id,
        builtin: builtin,
        settings: (
          name: name,
          template: template,
          url: optional('url'),
          ipParameter: optional('ip_parameter'),
          mapping: Map.unmodifiable(mapping),
          enabled: enabled,
          isDefault: isDefault,
        ),
      );
    }
    throw _invalid;
  }

  static void _requireDistinct<T>(Iterable<T> values) {
    final seen = <T>{};
    if (!values.every(seen.add)) throw _invalid;
  }

  static void _requireSuccess(Object? data) {
    if (data case {'success': true}) return;
    throw _invalid;
  }
}

/// No endpoint in this settings library is ever probed by the client.
bool validSettingsUrl(String value, {bool httpsOnly = false}) {
  final uri = Uri.tryParse(value);
  return value.length <= 2048 &&
      !RegExp(r'[\x00-\x20\x7f\\]').hasMatch(value) &&
      uri != null &&
      (uri.scheme == 'https' || (!httpsOnly && uri.scheme == 'http')) &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment;
}

/// Strip URL user info, paths, query parameters and fragments from display.
String settingsUrlLabel(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty) {
    return strings.addressHidden;
  }
  return '${uri.origin}${uri.path.isNotEmpty || uri.hasQuery || uri.hasFragment ? '/…' : ''}';
}
