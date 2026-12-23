import test from "node:test";
import assert from "node:assert/strict";
import {
  dnsDefaults,
  isDnsSettings,
  sameDnsSettings,
  sameDnsRow,
  readDnsObject,
  readMatches,
  writeMatches,
} from "../src/pages/dns/dnsDraft.ts";

test("DNS list comparisons include hidden fields and Hosts addresses", () => {
  const row = {
    id: 1,
    updated_at: 5,
    options_json: "{}",
    conditions_json: "{}",
    addresses: ["192.0.2.10", "2001:db8::10"],
  };
  assert.ok(sameDnsRow(row, structuredClone(row)));
  assert.equal(sameDnsRow(row, undefined), false);
  for (const change of [
    { id: 2 },
    { options_json: '{"tls":{}}' },
    { conditions_json: '{"domain":["two.test"]}' },
    { addresses: ["192.0.2.11"] },
  ])
    assert.equal(sameDnsRow(row, { ...row, ...change }), false);
});

test("a full DNS write requires both cards and all untouched fields", () => {
  assert.ok(isDnsSettings(dnsDefaults));
  for (const key of Object.keys(dnsDefaults)) {
    const next = { ...dnsDefaults };
    delete next[key];
    assert.equal(isDnsSettings(next), false);
    assert.equal(sameDnsSettings(dnsDefaults, next), false);
  }
  assert.equal(isDnsSettings({ ...dnsDefaults, enabled: "false" }), false);
  assert.equal(isDnsSettings(null), false);
  assert.equal(
    sameDnsSettings(dnsDefaults, {
      ...dnsDefaults,
      fakeip_inet4_range: "198.19.0.0/16",
    }),
    false,
  );
});

test("DNS server options retain nested settings and reject malformed objects", () => {
  const options = {
    tls: { enabled: true },
    headers: { Accept: ["text/plain"] },
  };
  assert.deepEqual(readDnsObject(JSON.stringify(options)), options);
  for (const raw of ["[]", "null", "{", "42"])
    assert.equal(readDnsObject(raw), null);
});

test("changing one match preserves all other conditions and their original types", () => {
  const input = {
    domain_suffix: ["one.test"],
    query_type: [1, 28],
    network: "udp",
    clash_mode: "rule",
  };
  const matches = readMatches(JSON.stringify(input));
  assert.deepEqual(writeMatches(matches), input);
  matches[0].text = "two.test\nthree.test";
  assert.deepEqual(writeMatches(matches), {
    ...input,
    domain_suffix: ["two.test", "three.test"],
  });
  matches[0].type = "network";
  assert.equal(writeMatches(matches), null);
});

test("unsupported conditions cannot be silently removed or truncated", () => {
  for (const raw of [
    '{"network":"udp","unknown":true}',
    '{"network":[]}',
    "{}",
    '{"domain":[{}]}',
  ]) {
    assert.equal(readMatches(raw), null);
  }
  assert.equal(readMatches('{"network":"udp"}', "logical"), null);
  assert.equal(
    writeMatches([{ type: "clash_mode", text: "rule\nglobal" }]),
    null,
  );
  assert.equal(writeMatches([{ type: "domain", text: " " }]), null);
});

test("editing query codes retains numbers, and blank clash mode defaults to rule", () => {
  assert.deepEqual(writeMatches([{ type: "query_type", text: "A\n28\n65" }]), {
    query_type: ["A", 28, 65],
  });
  assert.equal(writeMatches([{ type: "query_type", text: "65536" }]), null);
  assert.deepEqual(writeMatches([{ type: "clash_mode", text: "" }]), {
    clash_mode: "rule",
  });
});
