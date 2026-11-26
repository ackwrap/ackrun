part of 'dns_api.dart';

const dnsDomainConditions = {'domain': '精确域名', 'domain_suffix': '域名后缀'};

// The editable match types from DNSPage.vue. Other conditions (in particular
// device-source matches and custom logical rule trees) are not form fields.
const dnsRuleConditions = {
  'domain',
  'domain_suffix',
  'domain_keyword',
  'domain_regex',
  'geosite',
  'query_type',
  'network',
  'protocol',
  'clash_mode',
  'rule_set',
};

final _dnsQueryTypeName = RegExp(r'^[A-Z][A-Z0-9-]*$');
final _dnsDecimal = RegExp(r'^[0-9]+$');
final _privateDnsRegex = RegExp(
  r'[/@\x00-\x1f\x7f]|\b(?:Bearer|Basic)\s+'
  r'''|\b(?:token|password|passwd|secret|api[_-]?key|private[_-]?key|psk|uuid)["']?\s*[=:]''',
  caseSensitive: false,
);

String? dnsRuleValuesError(String condition, List<String> values) {
  if (!dnsRuleConditions.contains(condition)) return '不支持此 DNS 匹配条件。';
  if (condition == 'clash_mode') {
    if (values.length > 1) return 'Clash 模式只能填写一个值。';
    if (values.isEmpty) return null; // WebUI defaults to "rule".
  }
  if (values.isEmpty) return '请填写至少一个匹配值。';
  if (values.any((value) => value.isEmpty || value != value.trim())) {
    return '匹配值不能为空，也不能包含首尾空白。';
  }
  return switch (condition) {
    'domain' || 'domain_suffix' =>
      values.every(
            (value) => _validDomain(
              condition == 'domain_suffix' && value.startsWith('.')
                  ? value.substring(1)
                  : value,
            ),
          )
          ? null
          : '请填写域名或后缀，不支持通配符和 URL。',
    // The linked core compiles Go (RE2) patterns; Dart's JS-compatible
    // RegExp is not a substitute. Only check for sensitive inputs here.
    'domain_regex' =>
      values.any(_privateDnsRegex.hasMatch) ? '正则不能包含 URL 或凭据信息。' : null,
    'query_type' =>
      values.every(
            (value) =>
                _dnsQueryTypeName.hasMatch(value) ||
                _dnsQueryCode(value) != null,
          )
          ? null
          : '请输入大写 DNS 查询类型（如 A、AAAA）或 0–65535 的类型编号。',
    'network' =>
      values.every(const {'tcp', 'udp'}.contains) ? null : '网络类型只支持 tcp 或 udp。',
    'rule_set' || 'clash_mode' =>
      values.every((value) => dnsSafeLabel(value) != null)
          ? null
          : '请输入名称或标签，不含 URL 或凭据。',
    _ => values.every(_ruleToken.hasMatch) ? null : '请输入有效的匹配值，不含 URL 或凭据。',
  };
}

int? _dnsQueryCode(String value) {
  if (!_dnsDecimal.hasMatch(value)) return null;
  final number = int.tryParse(value, radix: 10);
  return number != null && number <= 65535 ? number : null;
}

Object _encodeDnsRuleValues(String condition, List<String> values) =>
    switch (condition) {
      'clash_mode' => values.firstOrNull ?? 'rule',
      'query_type' => [
        for (final value in values) _dnsQueryCode(value) ?? value,
      ],
      _ => values,
    };

List<String>? _decodeDnsRuleValues(String condition, Object? raw) {
  if (condition == 'clash_mode' && raw is! String) return null;
  final items = raw is List<Object?> ? raw : [raw];
  if (items.isEmpty) return null;
  final values = <String>[];
  for (final item in items) {
    switch (item) {
      case final String text:
        // Numeric strings aren't query-type codes in the core's JSON format.
        if (condition == 'query_type' && !_dnsQueryTypeName.hasMatch(text)) {
          return null;
        }
        values.add(text);
      case final int code when condition == 'query_type':
        values.add('$code');
      default:
        return null;
    }
  }
  return dnsRuleValuesError(condition, values) == null ? values : null;
}
