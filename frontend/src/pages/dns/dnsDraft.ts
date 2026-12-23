export const dnsDefaults = {
  enabled: true,
  final: "dns_proxy",
  proxy_final: "",
  strategy: "prefer_ipv4",
  disable_cache: false,
  disable_expire: false,
  independent_cache: false,
  independent_cache_supported: true,
  reverse_mapping: false,
  cache_capacity: 4096,
  client_subnet: "",
  fakeip_enabled: false,
  fakeip_inet4_range: "198.18.0.1/16",
  fakeip_inet6_range: "fc00::/18",
};

const globalFields = Object.keys(dnsDefaults) as (keyof typeof dnsDefaults)[];

export function isDnsSettings(value: unknown): value is typeof dnsDefaults {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  const data = value as Record<string, unknown>;
  return (
    globalFields.every((key) => typeof data[key] === typeof dnsDefaults[key]) &&
    Number.isSafeInteger(data.cache_capacity)
  );
}

export function sameDnsSettings(a: typeof dnsDefaults, b: typeof dnsDefaults) {
  return globalFields.every((key) => a[key] === b[key]);
}

// Options and conditions are JSON strings. Hosts contain an address list.
export function sameDnsRow<T extends { id: number }>(a: T, b?: T) {
  return (
    !!b &&
    Object.keys(a).length === Object.keys(b).length &&
    (Object.keys(a) as (keyof T)[]).every((key) =>
      Array.isArray(a[key])
        ? JSON.stringify(a[key]) === JSON.stringify(b[key])
        : a[key] === b[key],
    )
  );
}

export const conditions = [
  "domain",
  "domain_suffix",
  "domain_keyword",
  "domain_regex",
  "geosite",
  "query_type",
  "network",
  "protocol",
  "clash_mode",
  "rule_set",
];

export function readDnsObject(raw: string): Record<string, unknown> | null {
  try {
    const value = JSON.parse(raw);
    return value && typeof value === "object" && !Array.isArray(value)
      ? value
      : null;
  } catch {
    return null;
  }
}

export interface DnsMatch {
  type: string;
  text: string;
  original?: { type: string; text: string; value: unknown };
}

export interface DnsRuleDraft {
  id?: number;
  priority?: number;
  enabled: boolean;
  matches: DnsMatch[];
  server: string;
  disable_cache: boolean;
  rewrite_ttl: number;
  client_subnet: string;
}

export function readMatches(
  raw: string,
  ruleType = "default",
): DnsMatch[] | null {
  if (ruleType && ruleType !== "default") return null;
  const parsed = readDnsObject(raw);
  if (!parsed) return null;
  const matches: DnsMatch[] = [];
  for (const [type, value] of Object.entries(parsed)) {
    const values = Array.isArray(value) ? value : [value];
    if (
      !conditions.includes(type) ||
      !values.length ||
      (type === "clash_mode" && values.length !== 1) ||
      !values.every((v) =>
        typeof v === "string"
          ? v.trim() && !/[\r\n]/.test(v)
          : type === "query_type" && Number.isSafeInteger(v),
      )
    )
      return null;
    const text = values.join("\n");
    matches.push({ type, text, original: { type, text, value } });
  }
  return matches.length ? matches : null;
}

export function writeMatches(matches: DnsMatch[]) {
  const result: Record<string, unknown> = {};
  for (const { type, text, original } of matches) {
    if (!conditions.includes(type) || type in result) return null;
    const values = text
      .split("\n")
      .map((v) => v.trim())
      .filter(Boolean);
    if (type === "clash_mode" && !values.length) values.push("rule");
    if (!values.length || (type === "clash_mode" && values.length !== 1))
      return null;
    // Unchanged conditions may be scalars or arrays, including numeric DNS types.
    if (original?.type === type && original.text === text) {
      result[type] = original.value;
    } else if (type === "query_type") {
      if (
        values.some(
          (v) =>
            !/^[A-Z][A-Z0-9-]*$/.test(v) &&
            (!/^\d+$/.test(v) || Number(v) > 65535),
        )
      )
        return null;
      result[type] = values.map((v) => (/^\d+$/.test(v) ? Number(v) : v));
    } else {
      result[type] = type === "clash_mode" ? values[0] : values;
    }
  }
  return matches.length ? result : null;
}
