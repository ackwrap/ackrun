part of 'desktop_settings_api.dart';

class ExperimentalSettings {
  const ExperimentalSettings._(
    this._legacyController, {
    required this.cacheEnabled,
    required this.storeFakeIp,
    required this.storeDns,
  });

  final bool cacheEnabled, storeFakeIp, storeDns;
  // Older remote services replace all settings on PUT. Round-trip non-default
  // values only to those services, without exposing them to the settings UI.
  final ({String port, String secret})? _legacyController;

  ExperimentalSettings withCache({
    required bool cacheEnabled,
    required bool storeFakeIp,
    required bool storeDns,
  }) => ExperimentalSettings._(
    _legacyController,
    cacheEnabled: cacheEnabled,
    storeFakeIp: storeFakeIp,
    storeDns: storeDns,
  );

  bool sameValues(ExperimentalSettings other) =>
      _legacyController == other._legacyController &&
      cacheEnabled == other.cacheEnabled &&
      storeFakeIp == other.storeFakeIp &&
      storeDns == other.storeDns;
}

extension ExperimentalSettingsApi on DesktopSettingsApi {
  static const _path = ['settings', 'experimental'];

  Future<ExperimentalSettings> getExperimentalSettings() async {
    final data = await _request('GET', _path);
    if (data case {
      'cache_file_enabled': final bool cache,
      'cache_file_store_fakeip': final bool fakeIp,
      'cache_file_store_dns': final bool dns,
    }) {
      final port = data['clash_api_port'] ?? '9090';
      final secret = data['clash_api_secret'] ?? '';
      if (port is! String || secret is! String) {
        throw DesktopSettingsApi._invalid;
      }
      return ExperimentalSettings._(
        port != '9090' || secret.isNotEmpty
            ? (port: port, secret: secret)
            : null,
        cacheEnabled: cache,
        storeFakeIp: fakeIp,
        storeDns: dns,
      );
    }
    throw DesktopSettingsApi._invalid;
  }

  Future<void> setExperimentalSettings(ExperimentalSettings values) async {
    final legacy = values._legacyController;
    if (await _request(
          'PUT',
          _path,
          body: {
            if (legacy != null) ...{
              'clash_api_enabled': true,
              'clash_api_port': legacy.port,
              'clash_api_secret': legacy.secret,
            },
            'cache_file_enabled': values.cacheEnabled,
            'cache_file_store_fakeip': values.storeFakeIp,
            'cache_file_store_dns': values.storeDns,
          },
        )
        case {'success': true}) {
      return;
    }
    throw DesktopSettingsApi._invalid;
  }
}
