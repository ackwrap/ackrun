import test from "node:test";
import assert from "node:assert/strict";
import {
  buildAckTierConfigGroups,
  normalizeAckTierPreferencesPayload,
} from "../src/services/acktierConfigSchema.ts";

test("buildAckTierConfigGroups exposes connection, relay, and network toggle fields", () => {
  const groups = buildAckTierConfigGroups("zh");
  assert.equal(groups.length, 3);
  assert.deepEqual(
    groups.map((g) => g.fields.map((f) => f.key)),
    [
      ["server_url", "hostname", "tls_ca_file"],
      ["relay_mode", "relay_max_mbps"],
      ["enable_upnp", "enable_lan_discovery", "allow_insecure_http"],
    ],
  );
  assert.equal(buildAckTierConfigGroups("en")[0]?.label, "Connection settings");
});

test("normalizeAckTierPreferencesPayload trims strings and sanitizes relay fields", () => {
  assert.deepEqual(
    normalizeAckTierPreferencesPayload({
      server_url: "  http://192.168.1.2:8080  ",
      hostname: "  nas-node ",
      tls_ca_file: " /etc/ca.pem ",
      allow_insecure_http: true,
      enable_upnp: false,
      enable_lan_discovery: true,
      relay_mode: "bogus",
      relay_max_mbps: -5,
    }),
    {
      server_url: "http://192.168.1.2:8080",
      hostname: "nas-node",
      tls_ca_file: "/etc/ca.pem",
      allow_insecure_http: true,
      enable_upnp: false,
      enable_lan_discovery: true,
      relay_mode: "off",
      relay_max_mbps: 0,
    },
  );
});
