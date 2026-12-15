import { translate } from "../services/i18n.ts";
import type {
  ClashConnection,
  ConnectionsSnapshot,
  ProxyGroup,
  ProxyMap,
  ProxyNode,
} from "../services/clash";

const initialSegmenter =
  typeof Intl.Segmenter === "function"
    ? new Intl.Segmenter(undefined, { granularity: "grapheme" })
    : null;

export function activityInitial(label: string): string {
  const name = label.trim();
  const initial = initialSegmenter
    ? initialSegmenter.segment(name)[Symbol.iterator]().next().value?.segment
    : Array.from(name)[0];
  return (initial || "?").toUpperCase();
}

export function isProxyGroup(
  proxy: ProxyNode | ProxyGroup,
): proxy is ProxyGroup {
  return Array.isArray(proxy.all);
}

export function resolveProxyName(name: string, proxies: ProxyMap): string {
  const visited = new Set<string>();
  let current = name;
  while (current && !visited.has(current)) {
    visited.add(current);
    const next = proxies[current];
    if (!next?.all || !next.now) break;
    current = next.now;
  }
  return current || name;
}

export function connectionSource(connection: ClashConnection): string {
  const metadata = connection.metadata;
  if (metadata.process) return metadata.process;
  const path = metadata.processPath?.replace(/ \([^)]*\)$/, "");
  return path?.split(/[\\/]/).pop() || metadata.sourceIP || translate("未知来源");
}

export function connectionTarget(connection: ClashConnection): string {
  const host =
    connection.metadata.host || connection.metadata.destinationIP || translate("未知目标");
  const port = connection.metadata.destinationPort;
  return port ? `${host.includes(":") ? `[${host}]` : host}:${port}` : host;
}

export function connectionChain(connection: ClashConnection): string {
  return [...(connection.chains || [])].reverse().join(" › ");
}

// The table already shows the outbound. Shorten only generated Geo lists
// of a single kind; mixed conditions and non-route actions must stay intact.
export function connectionRuleSummary(rule: string): string {
  const condition = rule.replace(/ => route\(.*\)$/, "");
  const match = /^rule_set=(?:\[([^\]]+)\]|(\S+))$/.exec(condition);
  if (!match) return condition;
  const tags = (match[1] || match[2]).split(/\s+/);
  const prefix = tags[0].startsWith("geosite-") ? "geosite-" : "geoip-";
  if (!tags.every((tag) => tag.startsWith(prefix) && tag.length > prefix.length))
    return condition;
  const names = tags.slice(0, 2).map((tag) => tag.slice(prefix.length));
  const extra = tags.length > 2 ? " +" + (tags.length - 2) : "";
  return (prefix === "geosite-" ? "GeoSite" : "GeoIP") + " · " + names.join(", ") + extra;
}

export type ProxyGroupCategory = "policy" | "node_group";
export type LatencyTier = "good" | "mid" | "bad" | "none";

const builtinProxyNames = new Set([
  "direct",
  "block",
  "reject",
  "rejectdrop",
  "pass",
  "compatible",
]);

const protocolDisplayMap: Record<string, string> = {
  shadowsocks: "ss",
  shadowsocksr: "ssr",
  hysteria: "hy",
  hysteria2: "hy2",
  wireguard: "wg",
  selector: "selector",
  urltest: "urltest",
  fallback: "fallback",
  loadbalance: "lb",
  relay: "relay",
  direct: "direct",
  reject: "reject",
  block: "block",
};

export function isBuiltinProxyName(name: string): boolean {
  return builtinProxyNames.has(name.trim().toLowerCase());
}

export function classifyProxyGroup(
  group: ProxyGroup,
  proxies: ProxyMap,
): ProxyGroupCategory {
  if (group.name === "GLOBAL" || !group.all.length) return "policy";
  for (const memberName of group.all) {
    if (isBuiltinProxyName(memberName)) return "policy";
    const member = proxies[memberName];
    if (member && isProxyGroup(member)) return "policy";
  }
  return "node_group";
}

export function latestProxyDelay(
  name: string,
  proxies: ProxyMap,
  visited = new Set<string>(),
): number | null {
  if (!name || visited.has(name)) return null;
  visited.add(name);
  const proxy = proxies[name];
  if (!proxy) return null;
  if (Array.isArray(proxy.history) && proxy.history.length > 0) {
    for (let i = proxy.history.length - 1; i >= 0; i--) {
      const delay = proxy.history[i]?.delay;
      if (typeof delay === "number" && delay > 0) return delay;
    }
  }
  if (proxy.all && proxy.now) {
    return latestProxyDelay(proxy.now, proxies, visited);
  }
  return null;
}

export function latencyTier(delay: number | null | undefined): LatencyTier {
  if (typeof delay !== "number" || delay <= 0) return "none";
  if (delay <= 250) return "good";
  if (delay <= 600) return "mid";
  return "bad";
}

export interface GroupHealthDot {
  name: string;
  tier: LatencyTier;
  delay: number | null;
  selected: boolean;
}

export interface GroupHealthSummary {
  available: number;
  total: number;
  counts: Record<LatencyTier, number>;
  dots: GroupHealthDot[];
  segments: { tier: LatencyTier; percent: number }[];
}

export function groupHealthSummary(
  group: ProxyGroup,
  proxies: ProxyMap,
): GroupHealthSummary {
  const counts: Record<LatencyTier, number> = {
    good: 0,
    mid: 0,
    bad: 0,
    none: 0,
  };
  let available = 0;
  const dots: GroupHealthDot[] = group.all.map((name) => {
    const delay = latestProxyDelay(name, proxies);
    const tier = latencyTier(delay);
    counts[tier] += 1;
    if (delay !== null || isBuiltinProxyName(name)) {
      available += 1;
    }
    return {
      name,
      tier,
      delay,
      selected: group.now === name,
    };
  });
  const total = group.all.length;
  const tiers: LatencyTier[] = ["good", "mid", "bad", "none"];
  const segments =
    total === 0
      ? []
      : tiers
          .filter((tier) => counts[tier] > 0)
          .map((tier) => ({
            tier,
            percent: (counts[tier] / total) * 100,
          }));
  return { available, total, counts, dots, segments };
}

export function proxyProtocolLabel(
  proxy: ProxyNode | ProxyGroup | undefined,
  fallbackName = "",
): string {
  const rawType = (proxy?.type || "").trim().toLowerCase();
  if (!rawType) {
    const lower = fallbackName.trim().toLowerCase();
    return builtinProxyNames.has(lower) ? lower : "proxy";
  }
  const normalized = protocolDisplayMap[rawType] || rawType;
  if (proxy && isProxyGroup(proxy)) {
    return normalized;
  }
  if (rawType === "direct" || rawType === "reject" || rawType === "block") {
    return normalized;
  }
  return (proxy as ProxyNode)?.udp ? `${normalized} / udp` : normalized;
}

export function computeProxyChainRates(
  prevSnapshot: ConnectionsSnapshot | null,
  nextSnapshot: ConnectionsSnapshot | null,
  elapsedMs: number,
): Record<string, number> {
  if (!prevSnapshot || !nextSnapshot || elapsedMs <= 0) return {};
  const prevById = new Map<string, ClashConnection>();
  for (const item of prevSnapshot.connections) {
    prevById.set(item.id, item);
  }
  const seconds = elapsedMs / 1000;
  const rates: Record<string, number> = {};
  for (const item of nextSnapshot.connections) {
    const prev = prevById.get(item.id);
    if (!prev || !item.chains?.length) continue;
    const delta =
      Math.max(0, (item.download || 0) - (prev.download || 0)) +
      Math.max(0, (item.upload || 0) - (prev.upload || 0));
    if (delta <= 0) continue;
    const bytesPerSec = delta / seconds;
    const seen = new Set<string>();
    for (const chainName of item.chains) {
      if (!chainName || seen.has(chainName)) continue;
      seen.add(chainName);
      rates[chainName] = (rates[chainName] || 0) + bytesPerSec;
    }
  }
  return rates;
}

export function rememberConnections(
  history: ClashConnection[],
  incoming: ClashConnection[],
  limit = 200,
): ClashConnection[] {
  const records = new Map(history.map((item) => [item.id, item]));
  incoming.forEach((item) => records.set(item.id, item));
  return [...records.values()]
    .sort((a, b) => (Date.parse(b.start) || 0) - (Date.parse(a.start) || 0))
    .slice(0, limit);
}
