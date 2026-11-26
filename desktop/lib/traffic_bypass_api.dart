part of 'desktop_settings_api.dart';

enum TrafficBypassKind {
  process('process_name', '进程名称', 'easytier-core', '请输入有效的进程名称（最多 255 字节）。'),
  networkInterface('interface', '网络接口', 'easytier-tun', '请输入 1–15 个有效接口名字符。'),
  target('ip_cidr', '目标 IP/CIDR', '10.0.0.0/8', '请输入带前缀长度的 IPv4 或 IPv6 CIDR。'),
  source(
    'source_ip_cidr',
    '来源 IP/CIDR',
    '192.168.1.0/24',
    '请输入带前缀长度的 IPv4 或 IPv6 CIDR。',
  ),
  domain('domain_suffix', '域名后缀', 'example.com', '请输入域名后缀，不含协议、端口或路径。');

  const TrafficBypassKind(this.wire, this.label, this.example, this.invalid);
  final String wire, label, example, invalid;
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

  Future<void> setTrafficBypassRules(List<TrafficBypassRule> rules) async {
    if (await _request(
          'PUT',
          _path,
          body: {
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
