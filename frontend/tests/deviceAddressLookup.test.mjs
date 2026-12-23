import test from "node:test";
import assert from "node:assert/strict";
import {
  deviceAddressChoices,
  MAX_DEVICE_VALUES,
  uniqueRuleValues,
} from "../src/pages/rules/deviceRulePreview.ts";

const match = {
  source: "192.0.2.42/32",
  mac: "02:00:00:00:00:42",
  ipv6: ["2001:db8::1", "2001:db8::2"],
};

function choices(known = [], macAllowed = true) {
  return deviceAddressChoices(
    { mac_allowed: macAllowed, matches: [match] },
    new Set(known),
  )[0];
}

test("one action adds all missing IPv6 addresses without changing the MAC choice", () => {
  const row = choices();
  assert.deepEqual(row.missingIPv6, match.ipv6);
  const updated = choices(match.ipv6);
  assert.deepEqual(updated.missingIPv6, []);
  assert.equal(updated.addMAC, true);
  assert.deepEqual(updated.ipv6, match.ipv6);
});

test("existing draft values are left out of the additions", () => {
  const row = choices([match.ipv6[1], match.mac]);
  assert.deepEqual(row.missingIPv6, [match.ipv6[0]]);
  assert.equal(row.addMAC, false);
});

test("a MAC exclusion still allows IPv6 additions", () => {
  const row = choices([], false);
  assert.deepEqual(row.missingIPv6, match.ipv6);
  assert.equal(row.addMAC, false);
});

test("the saved rule counts subnets, IPv6 and MACs once per distinct trimmed line", () => {
  const draft = Array.from({ length: 125 }, (_, i) => `192.0.2.${i + 1}`);
  draft.push("192.0.2.0/24", match.mac, "  " + match.mac, "", match.ipv6[0]);
  assert.equal(uniqueRuleValues(draft.join("\n")).length, MAX_DEVICE_VALUES);
  draft.push(match.ipv6[1]);
  assert.equal(
    uniqueRuleValues(draft.join("\n")).length,
    MAX_DEVICE_VALUES + 1,
  );
});
