// Chrome check for geo_rule_workflow_test.dart. Only uses a local static copy
// of the WebUI and the same loopback fixture as the Flutter tests.
const assert = require("node:assert/strict");
const { spawn } = require("node:child_process");
const { mkdir, mkdtemp, readFile, writeFile } = require("node:fs/promises");
const { dirname, join } = require("node:path");
const { once } = require("node:events");
const { setTimeout: delay } = require("node:timers/promises");

const [chrome, dart, staticDir, out] = process.argv.slice(2);
const dialog = '[role="dialog"]';
const rulePath = "/api/v1/rules";
const token = "synthetic-geo-rule";
const nameField = 'input[placeholder="例如：🤖 OpenAI 代理"]';
const siteSearch = 'input[placeholder="例如 geolocation-!cn"]';
const ipSearch = 'input[placeholder="例如 cn"]';
const siteTag = "geolocation-!cn";
const customTag = "fixture-video@cn";

async function until(check, reason) {
  for (let i = 0; i < 160; i++) {
    const value = await check();
    if (value) return value;
    await delay(40);
  }
  throw new Error(`Missing result: ${reason}`);
}

async function devTools(endpoint, allowed) {
  const socket = new WebSocket(endpoint);
  await once(socket, "open");
  const pending = new Map();
  let id = 0;
  function send(method, params = {}) {
    const callId = ++id;
    const result = new Promise((resolve, reject) => pending.set(callId, { resolve, reject }));
    socket.send(JSON.stringify({ id: callId, method, params }));
    return result;
  }
  socket.addEventListener("message", ({ data }) => {
    const msg = JSON.parse(data);
    if (msg.method === "Fetch.requestPaused") {
      const { requestId, request } = msg.params;
      const isLocal = new URL(request.url).origin === allowed();
      void send(isLocal ? "Fetch.continueRequest" : "Fetch.failRequest",
        isLocal ? { requestId } : { requestId, errorReason: "BlockedByClient" });
    }
    if (!msg.id) return;
    const call = pending.get(msg.id);
    pending.delete(msg.id);
    if (msg.error) call.reject(new Error(msg.error.message));
    else call.resolve(msg.result);
  });
  const run = async (fn, ...args) => {
    const raw = await send("Runtime.evaluate", {
      expression: `(${fn})(${args.map((arg) => JSON.stringify(arg)).join(",")})`,
      returnByValue: true,
      awaitPromise: true,
    });
    if (raw.exceptionDetails) throw new Error(raw.result.description || "Evaluation failed");
    return raw.result.value;
  };
  await send("Page.enable");
  await send("Network.enable");
  await send("Fetch.enable");
  await send("Network.setExtraHTTPHeaders", { headers: { Authorization: `Bearer ${token}` } });
  return { send, run, close: () => socket.close() };
}

async function fixture() {
  const proc = spawn(dart, ["test/support/geo_rule_fixture.dart", staticDir], {
    stdio: ["ignore", "pipe", "inherit"],
  });
  let buffer = "";
  proc.stdout.on("data", (data) => { buffer += data; });
  try {
    const base = await until(() => buffer.match(/http:\/\/127\.0\.0\.1:\d+/)?.[0], "fixture URL");
    return { base, close: () => proc.kill() };
  } catch (error) {
    proc.kill();
    throw error;
  }
}

async function exercise(cdp, base, width, version) {
  const { run, send } = cdp;
  const receipt = async () => (await fetch(`${base}/_fixture/receipt`)).json();
  const writes = ({ calls }) => calls.filter(({ method }) => method !== "GET");
  const visibleText = async (selector, text, click = false) => run((s, t, click) => {
    const el = [...document.querySelectorAll(s)].find((node) =>
      node.textContent.trim().replace(/\s+/g, " ") === t &&
      node.getBoundingClientRect().height > 0 &&
      getComputedStyle(node).visibility === "visible" && !node.disabled);
    if (!el) return false;
    if (click) {
      el.scrollIntoView({ block: "nearest" });
      el.click();
    }
    return true;
  }, selector, text, click);
  const click = (text, scope = dialog) => until(
    () => visibleText(`${scope} button`, text, true), `button ${text}`);
  const current = (selector) => run((s) => document.querySelector(s)?.value, selector);
  const fill = (selector, text) => run((s, text) => {
    const el = document.querySelector(s);
    el.scrollIntoView({ block: "nearest" });
    el.focus();
    el.value = text;
    el.dispatchEvent(new Event(el.tagName === "SELECT" ? "change" : "input", { bubbles: true }));
  }, selector, text);
  const select = (value) => fill(`${dialog} select:has(option[value="${value}"])`, value);
  const enter = async () => {
    for (const type of ["rawKeyDown", "keyUp"]) {
      await send("Input.dispatchKeyEvent", { type, key: "Enter", code: "Enter", windowsVirtualKeyCode: 13 });
    }
  };
  const check = (label) => run((d, label) => {
    const el = [...document.querySelectorAll(`${d} label`)]
      .find((node) => node.textContent.includes(label) && node.querySelector('input[type="checkbox"]'));
    el.click();
  }, dialog, label);
  const open = async () => {
    await until(() => run(() => !!document.getElementById("rule-list-actions")), "rules page");
    await run(() => document.querySelector('button[aria-label="展开规则操作"]')?.click());
    await click("GEO 规则", "#rule-list-actions");
    await until(() => run((s) => !!document.querySelector(s), siteSearch), "GEO editor");
  };
  const row = (id, match) => until(() => run((id, text) =>
    document.querySelector(`[data-sort-id="${id}"]`)?.textContent.includes(text), id, match), "rules list readback");
  const snapshot = async () => {
    const { data } = await send("Page.captureScreenshot", { format: "png" });
    await writeFile(join(out, `chrome-${width}.png`), Buffer.from(data, "base64"));
  };

  await send("Emulation.setDeviceMetricsOverride", { width, height: 900, deviceScaleFactor: 1, mobile: false });
  await send("Page.navigate", { url: `${base}/rules` });
  await open();
  assert.equal(await current(nameField), "GeoSite 规则");
  assert.equal(await current('select:has(option[value="proxy"])'), "proxy");
  assert.equal(writes(await receipt()).length, 0);
  assert.equal((await receipt()).calls.filter(({ path }) => path.endsWith("/tags")).length, 0);
  const geometry = await run((d, search, name) => {
    const searchRect = document.querySelector(search).getBoundingClientRect();
    const addRect = document.querySelector(search).parentElement.querySelector("button").getBoundingClientRect();
    const nameRect = document.querySelector(name).getBoundingClientRect();
    const preview = document.querySelector(`${d} aside`).getBoundingClientRect();
    return { searchInline: addRect.left > searchRect.right, previewBesideForm: preview.left > nameRect.right };
  }, dialog, siteSearch, nameField);
  assert.equal(geometry.searchInline, width >= 640);
  assert.equal(geometry.previewBesideForm, width >= 1024);
  await fill(siteSearch, "geolocation");
  await until(async () => (await receipt()).calls.some(({ query }) => query?.q === "geolocation"), "filtered GeoSite query");
  await until(() => visibleText(`${dialog} button`, siteTag), "GeoSite suggestion");
  await snapshot();
  await click(siteTag);
  await fill(siteSearch, siteTag.toUpperCase());
  await enter();
  assert.equal(await current(`${dialog} textarea`), siteTag);
  await fill(siteSearch, customTag);
  await click("添加");
  await check("反向匹配");

  const chosen = `${siteTag}\n${customTag}`;
  assert.equal(await current(`${dialog} textarea`), chosen);
  const preview = () => run((d) => JSON.parse(document.querySelector(`${d} pre`).textContent.trim()), dialog);
  assert.deepEqual(await preview(), [{
    rule_set: [`geosite-${siteTag}`, `geosite-${customTag}`], action: "route", outbound: "proxy", invert: true,
  }]);
  await click("保存规则");
  await until(() => run((d) => document.querySelector(d)?.textContent.includes("合成节点组"), dialog), "strategy form");
  assert.equal(writes(await receipt()).length, 0);
  await click("取消");
  await until(() => run((s) => !!document.querySelector(s), siteSearch), "restored classification form");
  assert.equal(await current(`${dialog} textarea`), chosen);
  await click("保存规则");
  await until(() => run((d) => document.querySelector(d)?.textContent.includes("合成节点组"), dialog), "strategy reopened");
  await check("合成节点组");
  await click("保存");
  await row(100, `${siteTag}, ${customTag}`);

  await click("编辑", '[data-sort-id="100"]');
  await fill(`${dialog} textarea`, "unknown-fixture");
  await click("保存规则");
  await until(() => run(() => document.body.textContent.includes("无此合成分类")), "save failure");
  assert.equal(await current(`${dialog} textarea`), "unknown-fixture");
  await fill(`${dialog} textarea`, customTag);
  await click("保存规则");
  await until(() => run((d) => !document.querySelector(d), dialog), "edit closed after save");
  await row(100, customTag);

  await open();
  await fill(nameField, "GeoIP 合成规则");
  await select("geoip");
  await select("block");
  await fill(ipSearch, "priv");
  await until(async () => (await receipt()).calls.some(({ query }) => query?.q === "priv"), "filtered GeoIP query");
  await click("private");
  await fill(ipSearch, "cn");
  await enter();
  assert.deepEqual(await preview(), [{ rule_set: ["geoip-private", "geoip-cn"], action: "reject" }]);
  await click("保存规则");
  await row(101, "private, cn");

  const record = await receipt();
  assert.deepEqual(record.unexpected, []);
  assert.deepEqual(writes(record).map(({ status }) => status), [200, 400, 200, 200]);
  assert.deepEqual(record.rules.map(({ values }) => values), [[customTag], ["private", "cn"]]);
  await writeFile(join(out, `chrome-${width}.json`), JSON.stringify({ width, height: 900, version, ...geometry, ...record }, null, 2));
  console.log(`Chrome ${width}px: GeoSite and GeoIP query, POST/PUT, retry and readback passed`);
}

async function main() {
  if (!out) throw new Error("Usage from desktop/: node test/support/geo_rule_chrome.cjs <chrome.exe> <dart.exe> <static-dir> <evidence-dir>");
  await mkdir(out, { recursive: true });
  const profile = await mkdtemp(join(dirname(staticDir), "ackwrap-geo-chrome-"));
  const proc = spawn(chrome, [
    "--headless=new", "--remote-debugging-address=127.0.0.1", "--remote-debugging-port=0",
    `--user-data-dir=${profile}`, "--no-proxy-server", "--no-first-run",
    "--disable-background-networking", "--disable-component-update",
    "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1", "about:blank",
  ], { stdio: "ignore" });
  let cdp, active;
  try {
    const port = await until(async () => {
      try { return (await readFile(join(profile, "DevToolsActivePort"), "utf8")).split(/\r?\n/)[0]; }
      catch { return null; }
    }, "Chrome DevTools");
    const api = `http://127.0.0.1:${port}`;
    const targets = await (await fetch(`${api}/json/list`)).json();
    const version = (await (await fetch(`${api}/json/version`)).json()).Browser;
    cdp = await devTools(targets.find((target) => target.type === "page").webSocketDebuggerUrl, () => active);
    for (const width of [1440, 420]) {
      const local = await fixture();
      active = local.base;
      try { await exercise(cdp, active, width, version); }
      finally { local.close(); }
    }
  } finally {
    cdp?.close();
    proc.kill();
  }
}

main().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
