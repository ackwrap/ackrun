part of 'routing_api.dart';

typedef RuleShare = ({String code, int ruleCount});
typedef RuleImportResult = ({int created, int updated});

const _maxRuleImportCodeBytes = 1024 * 1024;

String? ruleImportCodeError(String code) {
  if (code.length > _maxRuleImportCodeBytes ||
      utf8.encode(code).length > _maxRuleImportCodeBytes) {
    return '规则分享码超过 1 MiB 限制。';
  }
  return code.trim().isEmpty ? '请粘贴规则分享码。' : null;
}

extension RuleSharingApi on RoutingApi {
  Future<RuleShare> shareRules() async {
    const route = ManagementRoute.getRulesShare;
    final data = await _request(route.method, route.bind(const {}));
    if (data case {
      'code': final String code,
      'rule_count': final int count,
    } when code.trim().isNotEmpty && count >= 0) {
      return (code: code, ruleCount: count);
    }
    throw RoutingApi._invalidResponse;
  }

  Future<RuleImportResult> importRules(String code) async {
    if (ruleImportCodeError(code) case final error?) {
      // Do not include the input in validation errors.
      throw ArgumentError(error);
    }
    const route = ManagementRoute.postRulesImport;
    final data = await _request(
      route.method,
      route.bind(const {}),
      body: {'code': code},
    );
    if (data
        case {
          'success': true,
          'created': final int created,
          'updated': final int updated,
          'rule_count': final int count,
        }
        when created >= 0 &&
            updated >= 0 &&
            count >= created &&
            count - created == updated) {
      return (created: created, updated: updated);
    }
    throw const RouteRuleWriteUnconfirmed();
  }
}
