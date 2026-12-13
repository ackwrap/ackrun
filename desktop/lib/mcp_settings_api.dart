part of 'desktop_settings_api.dart';

enum McpService {
  ackrun(
    ManagementRoute.getMcpSettings,
    ManagementRoute.putMcpSettings,
    '/mcp',
    'ackrun',
  ),
  ssh(
    ManagementRoute.getAdvancedSshMcpSettings,
    ManagementRoute.putAdvancedSshMcpSettings,
    '/mcp/ssh',
    'ackwrap-ssh',
  );

  const McpService(this.read, this.write, this.path, this.clientName);

  final ManagementRoute read, write;
  final String path, clientName;

  bool acceptsPath(String value) =>
      value == path || (this == ackrun && value == '/mcp/');
}

enum McpAccessMode {
  readOnly('read_only'),
  control('control'),
  full('full');

  const McpAccessMode(this.wire);
  final String wire;

  static McpAccessMode? parse(Object? wire) => switch (wire) {
    null || '' => readOnly,
    final String s => values.where((m) => m.wire == s).firstOrNull,
    _ => null,
  };
}

enum McpToolProfile {
  compact('compact'),
  full('full');

  const McpToolProfile(this.wire);
  final String wire;

  static McpToolProfile? parse(Object? wire) => switch (wire) {
    null || '' => compact,
    final String s => values.where((p) => p.wire == s).firstOrNull,
    _ => null,
  };
}

typedef SshMcpLocal = ({bool enabled, String name});

typedef McpSettings = ({
  bool enabled,
  bool tokenConfigured,
  String endpointPath,
  bool policyReported,
  McpAccessMode accessMode,
  McpToolProfile toolProfile,
  SshMcpLocal? local,
});

/// Keep the one-time credential out of the snapshot and record diagnostics.
class McpSettingsWrite {
  const McpSettingsWrite._(this.settings, this.issuedToken);

  final McpSettings settings;
  final String? issuedToken;
}

extension McpSettingsApi on DesktopSettingsApi {
  Future<McpSettings> getMcpSettings({
    McpService service = McpService.ackrun,
  }) async {
    final result = _parse(
      await _request(service.read.method, service.read.bind(const {})),
      service,
    );
    if (result.issuedToken != null) throw DesktopSettingsApi._invalid;
    return result.settings;
  }

  Future<McpSettingsWrite> setMcpSettings({
    required bool enabled,
    required bool generateToken,
    McpService service = McpService.ackrun,
    McpAccessMode? accessMode,
    McpToolProfile? toolProfile,
    SshMcpLocal? local,
  }) async {
    if (local != null &&
        (service != McpService.ssh ||
            normalizeSshMcpLocalName(local.name) != local.name)) {
      throw DesktopSettingsApi._invalid;
    }
    if ((accessMode != null || toolProfile != null) &&
        service != McpService.ackrun) {
      throw DesktopSettingsApi._invalid;
    }
    final result = _parse(
      await _request(
        service.write.method,
        service.write.bind(const {}),
        body: {
          'enabled': enabled,
          'generate_token': generateToken,
          if (accessMode != null) 'access_mode': accessMode.wire,
          if (toolProfile != null) 'tool_profile': toolProfile.wire,
          if (local != null) ...{
            'local_enabled': local.enabled,
            'local_name': local.name,
          },
        },
      ),
      service,
    );
    if (result.settings.enabled != enabled ||
        (accessMode != null && result.settings.accessMode != accessMode) ||
        (toolProfile != null && result.settings.toolProfile != toolProfile) ||
        (local != null && result.settings.local != local) ||
        (result.issuedToken != null) != generateToken) {
      throw DesktopSettingsApi._invalid;
    }
    return result;
  }

  static McpSettingsWrite _parse(Object? data, McpService service) {
    if (data
        case {
          'enabled': final bool enabled,
          'token_configured': final bool configured,
          'endpoint_path': final String path,
        }
        when (!enabled || configured) && service.acceptsPath(path)) {
      final accessMode = McpAccessMode.parse(data['access_mode']);
      final toolProfile = McpToolProfile.parse(data['tool_profile']);
      if (accessMode == null || toolProfile == null) {
        throw DesktopSettingsApi._invalid;
      }
      SshMcpLocal? local;
      if (service == McpService.ssh) {
        if (data
            case {
              'local_enabled': final bool useLocal,
              'local_name': final String name,
            }
            when normalizeSshMcpLocalName(name) == name) {
          local = (enabled: useLocal, name: name);
        } else {
          throw DesktopSettingsApi._invalid;
        }
      }
      final raw = data['token'];
      final settings = (
        enabled: enabled,
        tokenConfigured: configured,
        endpointPath: path,
        policyReported:
            data['access_mode'] != null &&
            data['access_mode'] != '' &&
            data['tool_profile'] != null &&
            data['tool_profile'] != '',
        accessMode: accessMode,
        toolProfile: toolProfile,
        local: local,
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

String? normalizeSshMcpLocalName(String input) {
  final name = input.trim();
  if (name.runes.length > 128 || name.contains(RegExp(r'[\r\n\x00]'))) {
    return null;
  }
  return name.isEmpty ? strings.host : name;
}

/// Validate an address for clipboard export only. Never resolve or connect to
/// the address typed in this field; the settings API stays on its own loopback.
Uri? parseMcpExportAddress(
  String input, {
  McpService service = McpService.ackrun,
}) {
  final text = input.trim();
  // Uri normalizes away an empty user-info marker.
  if (text.contains('@') || !validSettingsUrl(text)) return null;
  final uri = Uri.parse(text);
  if (uri.hasQuery ||
      uri.port < 1 ||
      uri.port > 65535 ||
      !service.acceptsPath(uri.path)) {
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
