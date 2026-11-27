part of 'desktop_settings_api.dart';

/// The fields owned by the experimental settings form. Keep the credential
/// out of diagnostic representations; a Dart record would print its values.
class ExperimentalSettings {
  const ExperimentalSettings({
    required this.port,
    required this.secret,
    required this.cacheEnabled,
    required this.storeFakeIp,
    required this.storeDns,
  });

  final String port, secret;
  final bool cacheEnabled, storeFakeIp, storeDns;

  bool sameValues(ExperimentalSettings other) =>
      port == other.port &&
      secret == other.secret &&
      cacheEnabled == other.cacheEnabled &&
      storeFakeIp == other.storeFakeIp &&
      storeDns == other.storeDns;
}

class ExperimentalSettingsSnapshot {
  const ExperimentalSettingsSnapshot._(this.values, this._dashboardFields);

  final ExperimentalSettings values;
  final Map<String, String> _dashboardFields;
}

extension ExperimentalSettingsApi on DesktopSettingsApi {
  static const _path = ['settings', 'experimental'];
  static const _secretKey = 'clash_api_secret';
  static const _dashboardKeys = [
    'clash_api_dashboard',
    'clash_api_external_ui',
    'clash_api_external_ui_download_url',
  ];

  Future<ExperimentalSettingsSnapshot> getExperimentalSettings() async {
    final data = await _request('GET', _path);
    if (data case {
      'clash_api_enabled': true,
      'clash_api_port': final String port,
      'cache_file_enabled': final bool cache,
      'cache_file_store_fakeip': final bool fakeIp,
      'cache_file_store_dns': final bool dns,
    }) {
      final strings = <String, String>{};
      for (final key in [_secretKey, ..._dashboardKeys]) {
        if (data.containsKey(key)) {
          final value = data[key];
          if (value is! String) throw DesktopSettingsApi._invalid;
          strings[key] = value;
        }
      }
      return ExperimentalSettingsSnapshot._(
        ExperimentalSettings(
          port: port.isEmpty ? '9090' : port,
          secret: strings.remove(_secretKey) ?? '',
          cacheEnabled: cache,
          storeFakeIp: fakeIp,
          storeDns: dns,
        ),
        strings,
      );
    }
    throw DesktopSettingsApi._invalid;
  }

  Future<void> setExperimentalSettings(
    ExperimentalSettings values, {
    required ExperimentalSettingsSnapshot latest,
  }) async {
    final port = normalizedExperimentalPort(values.port);
    if (port == null) throw ApiException(strings.flashApiPortNotValid);
    if (await _request(
          'PUT',
          _path,
          body: {
            // This endpoint replaces the settings. Carry the unedited dashboard
            // fields from the fresh GET; never render or act on their URLs here.
            ...latest._dashboardFields,
            'clash_api_enabled': true,
            'clash_api_port': port,
            _secretKey: values.secret,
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

String? normalizedExperimentalPort(String input) {
  final text = input.trim();
  if (text.isEmpty) return '9090';
  final port = int.tryParse(text, radix: 10);
  return port != null && port >= 1 && port <= 65535 ? text : null;
}
