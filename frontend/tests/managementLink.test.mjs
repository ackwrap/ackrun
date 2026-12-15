import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { runInNewContext } from "node:vm";
import {
  apiTokenRequired,
  establishAPISession,
  takeManagementToken,
} from "../src/services/apiAuth.ts";

const token = "example_only-A.42~token";
const template = readFileSync(
  new URL(
    "../../openwrt/luci/usr/lib/lua/luci/view/ackwrap/status.htm",
    import.meta.url,
  ),
  "utf8",
);

function luci(hostname) {
  const port = { defaultValue: "8181", value: "8181" };
  const password = { defaultValue: token, value: token };
  const fields = {
    'input[name="cbid.ackwrap.main.port"]': port,
    'input[name="cbid.ackwrap.main.api_token"]': password,
  };
  const button = {
    focus() {},
    addEventListener(event, handler) {
      assert.equal(event, "click");
      this.click = handler;
    },
  };
  const status = {};
  const copies = [];
  const context = {
    window: { location: { hostname } },
    navigator: { clipboard: { writeText: (value) => copies.push(value) } },
    document: {
      getElementById: (id) => (id === "aw-copy-management" ? button : status),
      querySelector: (selector) => fields[selector],
    },
  };
  runInNewContext(template.match(/<script>([\s\S]*?)<\/script>/)[1], context);
  return { button, copies, port, password, status, context };
}

function openLink(t, href) {
  const location = new URL(href);
  globalThis.window = {
    location,
    history: {
      state: { current: location.hash },
      replaceState(state, _title, url) {
        this.state = state;
        location.href = url;
      },
    },
  };
  t.after(() => delete globalThis.window);
  return location;
}

test("LuCI copies the direct WebUI address and the recipient consumes it once", async (t) => {
  const { button, copies } = luci("[2001:db8::1]");
  await button.click();
  const base = "http://[2001:db8::1]:8181/";
  assert.deepEqual(copies, [base + "#access_token=" + token]);
  const location = openLink(t, copies[0]);
  const value = takeManagementToken();
  assert.equal(value, token);
  assert.equal(location.href, base);
  assert.equal(window.history.state, null);
  assert.equal(takeManagementToken(), undefined);

  t.mock.method(globalThis, "fetch", async (url, options) => {
    assert.equal(url, "/api/v1/runtime");
    assert.equal(options.credentials, "same-origin");
    assert.equal(options.headers.Authorization, "Bearer " + token);
    return new Response(null, { status: 200 });
  });
  await establishAPISession(value);
});

test("HTTP fallback clears the temporary field on failure and can retry", async () => {
  const { button, context, status } = luci("router.test");
  context.navigator.clipboard = undefined;
  let field;
  context.document.body = {
    appendChild: (element) => {
      field = element;
    },
  };
  context.document.createElement = () => ({
    style: {},
    focus() {},
    select() {},
    setSelectionRange() {},
    remove() {
      field = undefined;
    },
  });
  context.document.execCommand = () => false;
  await button.click();
  assert.match(status.textContent, /复制失败/);
  assert.equal(field, undefined);
  assert.equal(button.disabled, false);

  let copied;
  context.document.execCommand = (action) => {
    copied = field.value;
    return action === "copy";
  };
  await button.click();
  assert.equal(copied, "http://router.test:8181/#access_token=" + token);
  assert.equal(field, undefined);
  assert.match(status.textContent, /已复制/);
});

test("LuCI does not copy unsaved credentials or invalid ports", async () => {
  const { button, copies, password, port } = luci("router.test");
  password.value = "autofilled_fixture";
  await button.click();
  password.value = token;
  port.value = "9090";
  await button.click();
  port.defaultValue = port.value = "65536";
  await button.click();
  assert.equal(copies.length, 0);
});

test("normal tab fragments survive and invalid link tokens are discarded", (t) => {
  const location = openLink(t, "http://router.test/nodes?view=1#node-groups");
  assert.equal(takeManagementToken(), undefined);
  assert.equal(location.hash, "#node-groups");
  location.hash = "#access_token=broken";
  assert.equal(takeManagementToken(), undefined);
  assert.equal(location.href, "http://router.test/nodes?view=1");
});

test("a revoked link returns to manual authentication", async (t) => {
  t.after(() => {
    apiTokenRequired.value = false;
  });
  t.mock.method(
    globalThis,
    "fetch",
    async () => new Response(null, { status: 401 }),
  );
  await assert.rejects(establishAPISession(token));
  assert.equal(apiTokenRequired.value, true);
});
