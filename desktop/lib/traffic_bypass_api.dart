part of 'desktop_settings_api.dart';

enum TrafficBypassKind {
  process('process_name', 'easytier-core'),
  networkInterface('interface', 'easytier-tun'),
  target('ip_cidr', '10.0.0.0/8'),
  source('source_ip_cidr', '192.168.1.0/24'),
  domain('domain_suffix', 'example.com');

  const TrafficBypassKind(this.wire, this.example);
  final String wire, example;

  String get label => switch (this) {
    process => strings.processName,
    networkInterface => strings.networkInterface,
    target => strings.objectiveIpCidr,
    source => strings.sourceIpCidr,
    domain => strings.domainSuffix,
  };

  String get invalid => switch (this) {
    process => strings.enterValidProcessNameUpTo,
    networkInterface => strings.enter115ValidInterfaceName,
    target => strings.enterIpv4OrIpv6CidrWith,
    source => strings.enterIpv4OrIpv6CidrWith,
    domain => strings.enterDomainNameSuffixWithoutProtocol,
  };
}

typedef TrafficBypassRule = ({
  TrafficBypassKind kind,
  String value,
  String remark,
});

extension TrafficBypassSettingsApi on DesktopSettingsApi {
  static const _path = ['settings', 'traffic-bypass'];

  Future<List<TrafficBypassRule>> getTrafficBypassRules() async {
    if (await _request('GET', _path) case {
      'rules': final List<Object?> rules,
    }) {
      return List.unmodifiable(rules.map(_parse));
    }
    throw DesktopSettingsApi._invalid;
  }

  Future<void> setTrafficBypassRules(
    List<TrafficBypassRule> rules, {
    bool confirmProtection = false,
  }) async {
    if (await _request(
          'PUT',
          _path,
          body: {
            if (confirmProtection) 'confirm_device_protection': true,
            'rules': [
              for (final rule in rules)
                {
                  'type': rule.kind.wire,
                  'value': rule.value,
                  'remark': rule.remark,
                },
            ],
          },
        )
        case {'success': true}) {
      return;
    }
    throw DesktopSettingsApi._invalid;
  }

  static TrafficBypassRule _parse(Object? data) {
    if (data case {'type': final String type, 'value': final String value}) {
      final kind = TrafficBypassKind.values
          .where((kind) => kind.wire == type)
          .firstOrNull;
      final remark = data['remark'] ?? '';
      if (kind != null && remark is String) {
        // Don't change saved rows implicitly. The API replaces the whole list,
        // so a format we can't round-trip must fail the read, not be omitted.
        return (kind: kind, value: value, remark: remark);
      }
    }
    throw DesktopSettingsApi._invalid;
  }
}

final _interfaceName = RegExp(r'^[A-Za-z0-9_.:@-]{1,15}$');
final _domainSuffix = RegExp(r'^[a-z0-9_*.-]{1,253}$');
final _addressPrefix = RegExp(r'^([0-9A-Fa-f.:]+)/([0-9]{1,3})$');
final _multilineBypassValue = RegExp(r'[\r\n\x00]');

/// The backend stores masked prefixes and lower-case suffixes. Normalize only
/// for validation, duplicate checks and readback comparison; never resolve a
/// name or touch a local interface.
String? normalizedTrafficBypassValue(TrafficBypassKind kind, String input) {
  final value = input.trim();
  return switch (kind) {
    TrafficBypassKind.process =>
      value.isNotEmpty &&
              utf8.encode(value).length <= 255 &&
              !_multilineBypassValue.hasMatch(value)
          ? value
          : null,
    TrafficBypassKind.networkInterface =>
      _interfaceName.hasMatch(value) ? value : null,
    TrafficBypassKind.target ||
    TrafficBypassKind.source => _maskedTrafficPrefix(value),
    TrafficBypassKind.domain => _normalizedDomainSuffix(value),
  };
}

bool validTrafficBypassRemark(String value) =>
    value.runes.length <= 200 && !_multilineBypassValue.hasMatch(value);

String? _normalizedDomainSuffix(String value) {
  final suffix =
      (value.endsWith('.') ? value.substring(0, value.length - 1) : value)
          .toLowerCase();
  return _domainSuffix.hasMatch(suffix) ? suffix : null;
}

String? _maskedTrafficPrefix(String value) {
  if (value.length > 49) return null;
  final match = _addressPrefix.firstMatch(value);
  if (match == null) return null;
  final address = InternetAddress.tryParse(match[1]!);
  if (address == null) return null;
  final length = int.parse(match[2]!);
  final bytes = address.rawAddress;
  if (length > bytes.length * 8) return null;
  for (var i = 0; i < bytes.length; i++) {
    final keep = (length - i * 8).clamp(0, 8);
    bytes[i] &= (0xff << (8 - keep)) & 0xff;
  }
  return '${InternetAddress.fromRawAddress(bytes).address}/$length';
}
