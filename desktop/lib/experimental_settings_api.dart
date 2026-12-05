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

extension ExperimentalSettingsApi on DesktopSettingsApi {
  static const _path = ['settings', 'experimental'];
  static const _secretKey = 'clash_api_secret';

  Future<ExperimentalSettings> getExperimentalSettings() async {
    final data = await _request('GET', _path);
    if (data case {
      'clash_api_enabled': true,
      'clash_api_port': final String port,
      'cache_file_enabled': final bool cache,
      'cache_file_store_fakeip': final bool fakeIp,
      'cache_file_store_dns': final bool dns,
    }) {
      final secret = data.containsKey(_secretKey) ? data[_secretKey] : '';
      if (secret is! String) throw DesktopSettingsApi._invalid;
      return ExperimentalSettings(
        port: port.isEmpty ? '9090' : port,
        secret: secret,
        cacheEnabled: cache,
        storeFakeIp: fakeIp,
        storeDns: dns,
      );
    }
    throw DesktopSettingsApi._invalid;
  }

  Future<void> setExperimentalSettings(ExperimentalSettings values) async {
    final port = normalizedExperimentalPort(values.port);
    if (port == null) throw ApiException(strings.flashApiPortNotValid);
    if (await _request(
          'PUT',
          _path,
          body: {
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
