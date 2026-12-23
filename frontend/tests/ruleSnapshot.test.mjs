import test from "node:test";
import assert from "node:assert/strict";
import { sameRuleSnapshot } from "../src/pages/rules/ruleSnapshot.ts";

const device = {
  id: 2,
  created_at: 3,
  updated_at: 4,
  is_system: false,
  name: "Device",
  enabled: true,
  priority: 1,
  rule_type: "source_ip_cidr",
  values: ["192.0.2.10/32"],
  direct_domains: ["one.test"],
  outbound: "proxy",
  invert: false,
};

test("an outdated route cannot overwrite same-second edits or another rule", () => {
  assert.ok(sameRuleSnapshot(device, structuredClone(device)));
  assert.equal(sameRuleSnapshot(device, undefined), false);
  for (const change of [
    { id: 4 },
    { created_at: 9 },
    { is_system: true },
    { system_key: "global_direct" },
    { name: "changed" },
    { enabled: false },
    { priority: 2 },
    { rule_type: "domain" },
    { values: ["192.0.2.11/32"] },
    { direct_domains: ["two.test"] },
    { direct_domains: undefined },
    { outbound: "direct" },
    { invert: true },
  ])
    assert.equal(sameRuleSnapshot(device, { ...device, ...change }), false);
});

test("omitted and empty device allowlists are equivalent", () => {
  assert.ok(
    sameRuleSnapshot(
      { ...device, values: null, direct_domains: null },
      { ...device, values: [], direct_domains: [] },
    ),
  );
  assert.ok(
    sameRuleSnapshot(
      { ...device, direct_domains: [] },
      { ...device, direct_domains: undefined },
    ),
  );
});
