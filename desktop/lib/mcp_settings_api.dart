part of 'desktop_settings_api.dart';

typedef McpSettings = ({
  bool enabled,
  bool tokenConfigured,
  String endpointPath,
});

/// Keep the one-time credential out of the snapshot and record diagnostics.
class McpSettingsWrite {
  const McpSettingsWrite._(this.settings, this.issuedToken);

  final McpSettings settings;
  final String? issuedToken;
}

extension McpSettingsApi on DesktopSettingsApi {
  static const _settingsPath = ['mcp', 'settings'];

  Future<McpSettings> getMcpSettings() async {
    final result = _parse(await _request('GET', _settingsPath));
    if (result.issuedToken != null) throw DesktopSettingsApi._invalid;
    return result.settings;
  }

  Future<McpSettingsWrite> setMcpSettings({
    required bool enabled,
    required bool generateToken,
  }) async {
    final result = _parse(
      await _request(
        'PUT',
        _settingsPath,
        body: {'enabled': enabled, 'generate_token': generateToken},
      ),
    );
    if (result.settings.enabled != enabled ||
        (result.issuedToken != null) != generateToken) {
      throw DesktopSettingsApi._invalid;
    }
    return result;
  }

  static McpSettingsWrite _parse(Object? data) {
    if (data case {
      'enabled': final bool enabled,
      'token_configured': final bool configured,
      'endpoint_path': final String path,
    } when (!enabled || configured) && _mcpEndpointPaths.contains(path)) {
      final raw = data['token'];
      final settings = (
        enabled: enabled,
        tokenConfigured: configured,
        endpointPath: path,
      );
      if (raw == null || raw == '') return McpSettingsWrite._(settings, null);
      if (configured &&
          raw is String &&
          raw.length >= 32 &&
          raw.length <= 256 &&
          raw.codeUnits.every((c) => c >= 33 && c <= 126)) {
        return McpSettingsWrite._(settings, raw);
      }
    }
    throw DesktopSettingsApi._invalid;
  }
}

const _mcpEndpointPaths = {'/mcp', '/mcp/'};

/// Validate an address for clipboard export only. Never resolve or connect to
/// the address typed in this field; the settings API stays on its own loopback.
Uri? parseMcpExportAddress(String input) {
  final text = input.trim();
  // Uri normalizes away an empty user-info marker.
  if (text.contains('@') || !validSettingsUrl(text)) return null;
  final uri = Uri.parse(text);
  if (uri.hasQuery ||
      uri.port < 1 ||
      uri.port > 65535 ||
      !_mcpEndpointPaths.contains(uri.path)) {
    return null;
  }
  if (uri.host == 'localhost') return uri;
  final address = InternetAddress.tryParse(uri.host);
  if (address == null || !_isMcpLan(address)) return null;
  return uri;
}

bool _isMcpLan(InternetAddress address) {
  if (address.isLoopback) return true;
  final bytes = address.rawAddress;
  if (bytes.length == 4) return _mcpLanV4(bytes[0], bytes[1]);
  if (bytes.length != 16) return false;
  if (bytes.take(10).every((byte) => byte == 0) &&
      bytes[10] == 255 &&
      bytes[11] == 255) {
    return bytes[12] == 127 || _mcpLanV4(bytes[12], bytes[13]);
  }
  return bytes[0] & 0xfe == 0xfc || bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80;
}

bool _mcpLanV4(int first, int second) =>
    first == 10 ||
    first == 172 && second >= 16 && second <= 31 ||
    first == 192 && second == 168 ||
    first == 169 && second == 254;
