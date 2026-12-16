import test from "node:test";
import assert from "node:assert/strict";
import {
  activityInitial,
  classifyProxyGroup,
  computeProxyChainRates,
  connectionChain,
  connectionRuleSummary,
  connectionSource,
  connectionTarget,
  groupHealthSummary,
  latencyTier,
  latestProxyDelay,
  proxyProtocolLabel,
  rememberConnections,
  resolveProxyName,
} from "../src/utils/controlActivity.ts";

const connection = (id, start = "2026-11-03T10:00:00Z") => ({
  id,
  start,
  metadata: {},
  upload: 0,
  download: 0,
});

test("activity initials preserve whole emoji and composed characters", () => {
  for (const [name, expected] of [
    ["  proxy", "P"],
    ["🎯 Apple", "🎯"],
    ["🇭🇰 香港", "🇭🇰"],
    ["👩🏽‍💻 工作", "👩🏽‍💻"],
    ["e\u0301quipe", "E\u0301"],
    ["节点", "节"],
    [" ", "?"],
  ]) {
    assert.equal(activityInitial(name), expected);
  }
});

test("connection labels handle Windows processes and IPv6", () => {
  const item = {
    ...connection("one"),
    metadata: {
      processPath: "C:\\Apps\\browser.exe (1000)",
      destinationIP: "2001:db8::1",
      destinationPort: "443",
    },
  };
  assert.equal(connectionSource(item), "browser.exe");
  assert.equal(connectionTarget(item), "[2001:db8::1]:443");
});

test("route summaries keep the original chain and rule available for details", () => {
  const item = {
    ...connection("one"),
    chains: ["node", "group"],
    rule: "rule_set=[geosite-mail geosite-news geosite-shop] => route(group)",
  };
  assert.equal(connectionChain(item), "group › node");
  assert.deepEqual(item.chains, ["node", "group"]);
  assert.equal(connectionChain(connection("empty")), "");
  assert.equal(connectionRuleSummary(item.rule), "GeoSite · mail, news +1");
  assert.equal(connectionRuleSummary("rule_set=geoip-test"), "GeoIP · test");
  assert.equal(connectionRuleSummary("domain=example.org => route(direct)"), "domain=example.org");
  for (const rule of [
    "final",
    "rule_set=[geosite-mail geoip-test]",
    "rule_set=[custom rule]",
    "rule_set=geosite-news => reject",
    "source_ip_cidr=192.0.2.1/32 rule_set=geosite-mail",
  ]) {
    assert.equal(connectionRuleSummary(rule), rule);
  }
});

test("recent requests update by identity, retain closed records and cap history", () => {
  const older = connection("old", "2026-11-03T09:00:00Z");
  const current = connection("current");
  const history = rememberConnections(
    [older, current],
    [{ ...current, download: 1024 }, connection("new", "2026-11-03T11:00:00Z")],
    2,
  );
  assert.deepEqual(
    history.map((item) => item.id),
    ["new", "current"],
  );
  assert.equal(history[1].download, 1024);
  assert.equal(rememberConnections([older], [current]).length, 2);
});

test("nested proxy selection resolves to the node and detects cycles", () => {
  assert.equal(
    resolveProxyName("Proxy", {
      Proxy: { all: ["Auto"], now: "Auto" },
      Auto: { all: ["test-node"], now: "test-node" },
    }),
    "test-node",
  );
  assert.equal(
    resolveProxyName("Proxy", {
      Proxy: { all: ["Auto"], now: "Auto" },
      Auto: { all: ["Proxy"], now: "Proxy" },
    }),
    "Proxy",
  );
});

test("proxy group classification, latency helpers and protocol labels", () => {
  const proxies = {
    GLOBAL: {
      name: "GLOBAL",
      type: "Fallback",
      all: ["HK", "n1"],
      now: "HK",
      history: [],
    },
    HK: {
      name: "HK",
      type: "Selector",
      all: ["n1", "n2", "n3"],
      now: "n1",
      history: [],
    },
    Proxy: {
      name: "Proxy",
      type: "Selector",
      all: ["HK", "direct"],
      now: "HK",
      history: [],
    },
    n1: {
      name: "n1",
      type: "VLESS",
      udp: true,
      history: [{ time: "2026-12-04T00:00:00Z", delay: 108 }],
    },
    n2: {
      name: "n2",
      type: "Hysteria2",
      udp: true,
      history: [{ time: "2026-12-04T00:00:00Z", delay: 380 }],
    },
    n3: {
      name: "n3",
      type: "Trojan",
      udp: false,
      history: [],
    },
  };

  assert.equal(classifyProxyGroup(proxies.GLOBAL, proxies), "policy");
  assert.equal(classifyProxyGroup(proxies.Proxy, proxies), "policy");
  assert.equal(classifyProxyGroup(proxies.HK, proxies), "node_group");

  assert.equal(latestProxyDelay("Proxy", proxies), 108);
  assert.equal(latestProxyDelay("n3", proxies), null);
  assert.equal(latencyTier(108), "good");
  assert.equal(latencyTier(380), "mid");
  assert.equal(latencyTier(720), "bad");
  assert.equal(latencyTier(null), "none");

  const summary = groupHealthSummary(proxies.HK, proxies);
  assert.equal(summary.available, 2);
  assert.equal(summary.total, 3);
  assert.deepEqual(summary.counts, { good: 1, mid: 1, bad: 0, none: 1 });
  assert.equal(summary.dots[0].selected, true);

  assert.equal(proxyProtocolLabel(proxies.n1), "vless / udp");
  assert.equal(proxyProtocolLabel(proxies.n2), "hy2 / udp");
  assert.equal(proxyProtocolLabel(proxies.n3), "trojan");
  assert.equal(proxyProtocolLabel(undefined, "direct"), "direct");
});

test("computeProxyChainRates aggregates delta bytes across chains", () => {
  const prev = {
    connections: [
      { id: "c1", chains: ["n1", "HK", "Proxy"], download: 1000, upload: 200 },
    ],
  };
  const next = {
    connections: [
      { id: "c1", chains: ["n1", "HK", "Proxy"], download: 3000, upload: 700 },
      { id: "c2", chains: ["n2", "HK"], download: 500, upload: 0 },
    ],
  };
  const rates = computeProxyChainRates(prev, next, 2000);
  assert.equal(rates.n1, 1250);
  assert.equal(rates.HK, 1250);
  assert.equal(rates.Proxy, 1250);
  assert.equal(rates.n2, undefined);
});
