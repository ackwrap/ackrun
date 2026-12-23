import type { RouteRule } from "@/services/types";

function sameList(a?: string[] | null, b?: string[] | null) {
  const left = a ?? [];
  const right = b ?? [];
  return (
    left.length === right.length &&
    left.every((value, index) => value === right[index])
  );
}

// A timestamp alone cannot distinguish multiple edits within the same second.
export function sameRuleSnapshot(expected: RouteRule, actual?: RouteRule) {
  return (
    !!actual &&
    expected.id === actual.id &&
    expected.created_at === actual.created_at &&
    expected.is_system === actual.is_system &&
    expected.system_key === actual.system_key &&
    expected.name === actual.name &&
    expected.enabled === actual.enabled &&
    expected.priority === actual.priority &&
    expected.rule_type === actual.rule_type &&
    expected.outbound === actual.outbound &&
    expected.invert === actual.invert &&
    sameList(expected.values, actual.values) &&
    sameList(expected.direct_domains, actual.direct_domains)
  );
}
