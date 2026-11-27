const _redacted = '[REDACTED]';

// The backend already masks its known secret fields; protect credentials in
// nested user options and URLs before keeping or copying the local preview.
const _credentials = {
  'auth',
  'auth_key',
  'auth_str',
  'authorization',
  'proxy_authorization',
  'cookie',
  'set_cookie',
  'credentials',
  'key',
  'key_path',
  'pin',
  'psk',
  'preshared_key',
  'pre_shared_key',
  'user',
  'username',
  'uuid',
};
final _credentialSuffix = RegExp(
  r'(?:^|_)(?:password|passphrase|secret|token|private_key|client_key|static_key|mca_key|api_key)(?:_path)?$',
);
final _urls = RegExp(r'\b[a-z][a-z0-9+.-]*://[^\s"<>]+', caseSensitive: false);
final _userinfo = RegExp(
  r'^([a-z][a-z0-9+.-]*://)[^/?#]*@',
  caseSensitive: false,
);
final _urlSuffix = RegExp(r'[?#]');

Map<String, Object?> configPreviewValues(
  Map<String, Object?> config, {
  String? managementToken,
}) {
  String redactToken(String text) =>
      managementToken == null || managementToken.isEmpty
      ? text
      : text.replaceAll(managementToken, _redacted);

  Object? sanitize(Object? value) {
    if (value is Map<String, Object?>) {
      return Map<String, Object?>.unmodifiable({
        for (final entry in value.entries)
          redactToken(entry.key): switch (entry.key
              .toLowerCase()
              .trim()
              .replaceAll('-', '_')) {
            final key
                when _credentials.contains(key) ||
                    _credentialSuffix.hasMatch(key) =>
              entry.value == null || entry.value == ''
                  ? entry.value
                  : _redacted,
            'rules' when entry.value is List<Object?> =>
              List<Object?>.unmodifiable(
                (entry.value as List<Object?>)
                    .where((rule) => !_isDeviceRule(rule))
                    .map(sanitize),
              ),
            _ => sanitize(entry.value),
          },
      });
    }
    if (value is List<Object?>) {
      return List<Object?>.unmodifiable(value.map(sanitize));
    }
    if (value is String) {
      return redactToken(value).replaceAllMapped(_urls, (match) {
        final url = match[0]!;
        final scheme = url.substring(0, url.indexOf('://')).toLowerCase();
        if (!const {
          'file',
          'http',
          'https',
          'h3',
          'quic',
          'tcp',
          'tls',
          'udp',
        }.contains(scheme)) {
          return _redacted; // Do not retain encoded proxy sharing links.
        }
        final address = url.replaceFirstMapped(_userinfo, (user) => user[1]!);
        final suffix = _urlSuffix.firstMatch(address);
        return suffix == null
            ? address
            : '${address.substring(0, suffix.end)}$_redacted';
      });
    }
    return value;
  }

  return sanitize(config) as Map<String, Object?>;
}

bool _isDeviceRule(Object? value) {
  if (value is! Map<String, Object?>) return false;
  if (value.containsKey('source_ip_cidr') ||
      value.containsKey('source_mac_address') ||
      value.containsKey('source_hostname')) {
    return true;
  }
  final children = value['rules'];
  return children is List<Object?> && children.any(_isDeviceRule);
}
