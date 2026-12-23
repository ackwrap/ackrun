import test from "node:test";
import assert from "node:assert/strict";
import {
  readDnsObject,
  readMatches,
  writeMatches,
} from "../src/pages/dns/dnsDraft.ts";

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
