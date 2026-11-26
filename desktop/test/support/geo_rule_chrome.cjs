// Chrome check for the routing workflows. Uses an offline WebUI copy
// and the same loopback fixture as the Flutter tests.
const assert = require("node:assert/strict");
const { spawn } = require("node:child_process");
const { mkdir, mkdtemp, readFile, writeFile } = require("node:fs/promises");
const { dirname, join } = require("node:path");
const { once } = require("node:events");
const { setTimeout: delay } = require("node:timers/promises");
const exerciseStrategy = require("./rule_strategy_chrome.cjs");

const [chrome, dart, staticDir, out, mode] = process.argv.slice(2);
const sharing = mode === "--sharing";
const mixed = mode === "--mixed";
const strategy = mode === "--strategy";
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
  const proc = spawn(dart, ["test/support/geo_rule_fixture.dart", staticDir, ...(sharing || strategy ? [mode] : [])], {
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

async function exerciseSharing({ base, width, version, run, receipt, row, ruleAction, click, fill, snapshot }) {
  const field = 'textarea[placeholder="粘贴 Base64 规则分享码"]';
  const input = await (await fetch(`${base}/_fixture/import-input`)).json();
  const mutations = (record) => record.calls.filter(({ method }) => method !== "GET");
  const hasText = (text) => run((text) => document.body.textContent.includes(text), text);
  const currentIs = (value) => run((s, v) => document.querySelector(s)?.value === v, field, value);
  const openImport = async () => {
    await ruleAction("导入");
    await until(() => currentIs(""), "empty import dialog");
  };
  const confirmDisabled = () => run((d) =>
    [...document.querySelectorAll(`${d} footer button`)].find((b) =>
      b.textContent.includes("导入并合并")).disabled, dialog);

  await row(3, "before.example.invalid");
  const menu = await ruleAction("分享");
  await until(() => hasText("规则分享码已复制，共 2 条自定义规则"), "clipboard success");
  assert.equal(await run((code) => window.fixtureCopies.length === 1 && window.fixtureCopies[0] === code, input.share), true);
  assert.equal(await hasText(input.share), false);
  assert.equal((await receipt()).calls.filter(({ path }) => path === `${rulePath}/share`).length, 1);

  await openImport();
  assert.equal(await confirmDisabled(), true);
  const geometry = await run((d, s) => ({
    dialogWidth: document.querySelector(`${d} .aw-dialog`).getBoundingClientRect().width,
    codeHeight: document.querySelector(s).getBoundingClientRect().height,
  }), dialog, field);
  assert.equal(geometry.dialogWidth, width >= 640 ? 760 : width - 32);
  assert.equal(geometry.codeHeight, 224);
  await snapshot(); // Take the screenshot before any code is entered.

  await fill(field, " \n ");
  assert.equal(await confirmDisabled(), true);
  await fill(field, input.import);
  await click("取消");
  await until(() => run((d) => !document.querySelector(d), dialog), "cancelled import");
  assert.equal(mutations(await receipt()).length, 0);

  await openImport();
  await fill(field, input.invalid);
  await click("导入并合并");
  await until(() => hasText("规则导入失败"), "HTTP 400 feedback");
  assert.equal(await currentIs(input.invalid), true);
  assert.equal(mutations(await receipt())[0].status, 400);
  await row(3, "before.example.invalid");

  await fill(field, input.import);
  await click("导入并合并");
  await until(() => hasText("规则导入完成：新增 1，更新 1"), "successful merge feedback");
  await row(3, "after.example.invalid");
  await row(5, "new.example.invalid");
  await row(2, "keep.example.invalid");
  await row(4, "proxy");
  assert.deepEqual(await run(() =>
    [...document.querySelectorAll("[data-sort-id]")].map((r) => Number(r.dataset.sortId))),
  [1, 3, 5, 2, 4]);
  const record = await receipt();
  const writes = mutations(record);
  assert.deepEqual(writes.map(({ status, fixtureCode }) => [status, fixtureCode]), [[400, "invalid"], [200, "valid"]]);
  assert.deepEqual(record.unexpected, []);
  assert(record.calls.slice(record.calls.indexOf(writes[1]) + 1)
    .some(({ method, path, status }) => method === "GET" && path === rulePath && status === 200));
  await writeFile(join(out, `chrome-${width}.json`), JSON.stringify({
    width, height: 900, version, ...geometry, menu, copied: true, cancelWrites: 0, ...record,
  }, null, 2));
  console.log(`Chrome ${width}px: clipboard capture, cancel (0 writes), import 400/200 and merged list passed`);
}

async function exerciseMixed({ width, version, run, receipt, row, ruleAction, click, fill, current, check, snapshot, writes }) {
  const mainType = `${dialog} select:has(option[value="mixed"])`;
  const valueArea = `${dialog} textarea`;
  const conditionGrid = `${dialog} div:has(> label > select > option[value="process_name"]):not(:has(> label > select > option[value="mixed"]))`;
  const conditionType = `${conditionGrid} > label > select`;
  const conditionInput = `${conditionGrid} > label > input`;
  const deleteCondition = (index) => run((d, index) =>
    document.querySelectorAll(`${d} button[title="删除条件"]`)[index].click(), dialog, index);
  const open = async () => {
    await ruleAction("自定义规则");
    await until(() => run((s) => Boolean(document.querySelector(s)), mainType), "custom editor");
  };
  const closed = () => run((d) => !document.querySelector(d), dialog);
  const readPreview = () => run((d) => JSON.parse(document.querySelector(`${d} pre`).textContent.trim()), dialog);
  const first = "first.example.invalid";
  const second = "second.example.invalid";
  const name = "合成混合规则";

  await open();
  await fill(valueArea, first);
  await fill(mainType, "mixed");
  assert.equal(await current(conditionInput), first);
  await click("添加条件");
  await fill(conditionInput, "discard.example.invalid", 1);
  await deleteCondition(1);
  await fill(mainType, "domain_suffix");
  assert.equal(await current(valueArea), first);
  await click("取消");
  await until(closed, "cancelled mixed form");
  assert.equal(writes(await receipt()).length, 0);

  await open();
  await fill(nameField, name);
  await fill(mainType, "mixed");
  assert.equal(await current(conditionType), "domain_suffix");
  assert.deepEqual(await readPreview(), []);
  const geometry = await run((d, s, input, name) => ({
    dialogWidth: document.querySelector(`${d} .aw-dialog`).getBoundingClientRect().width,
    typesInline: document.querySelector(input).getBoundingClientRect().left >
      document.querySelector(s).getBoundingClientRect().right,
    previewBesideForm: document.querySelector(`${d} aside`).getBoundingClientRect().left >
      document.querySelector(name).getBoundingClientRect().right,
  }), dialog, conditionType, conditionInput, nameField);
  assert.equal(geometry.typesInline, width >= 640);
  assert.equal(geometry.previewBesideForm, width >= 1024);
  await fill(conditionInput, first);

  for (const [index, [type, value]] of [
    ["ip_cidr", "2001:db8::/32"],
    ["geosite", customTag],
    ["domain_suffix", second],
    ["rule_set", "fixture-rule-set"],
  ].entries()) {
    await click("添加条件");
    if (type !== "domain_suffix") await fill(conditionType, type, index + 1);
    await fill(conditionInput, value, index + 1);
    if (type === "geosite") {
      await until(async () =>
        (await receipt()).calls.some(({ query }) => query?.q === customTag),
      "inline GeoSite query");
    }
  }
  await fill(`${dialog} select:has(option[value="proxy"])`, "proxy");
  await check("反向匹配");
  const preview = await readPreview();
  assert.deepEqual(preview, [
    { domain_suffix: [first, second], action: "route", outbound: "proxy", invert: true },
    { ip_cidr: ["2001:db8::/32"], action: "route", outbound: "proxy", invert: true },
    { rule_set: [`geosite-${customTag}`, "fixture-rule-set"], action: "route", outbound: "proxy", invert: true },
  ]);
  await run((s) => document.querySelector(s).scrollIntoView({ block: "center" }), conditionType);
  await snapshot();
  await click("保存规则");
  await until(() => run((d) => document.querySelector(d)?.textContent.includes("合成节点组"), dialog), "mixed strategy options");
  assert.equal(writes(await receipt()).length, 0);
  await check("合成节点组");
  await click("保存");
  const createdValues = [
    `domain_suffix:${first}`, "ip_cidr:2001:db8::/32", `geosite:${customTag}`,
    `domain_suffix:${second}`, "rule_set:fixture-rule-set",
  ];
  await row(100, createdValues.join(", "));
  const binding = (await receipt()).mixedBindings["100"];
  assert.deepEqual(binding.referenced_group_ids, [7]);

  await click("编辑", '[data-sort-id="100"]');
  assert.equal(await current(conditionInput, 1), "2001:db8::/32");
  await deleteCondition(1);
  assert.equal(await current(conditionInput, 1), customTag);
  await fill(conditionInput, "unknown-fixture", 1);
  await click("保存规则");
  await until(() => run(() => document.body.textContent.includes("无此合成分类")), "mixed save rejection");
  assert.equal(await current(conditionInput, 1), "unknown-fixture");
  await row(100, createdValues.join(", "));
  await fill(conditionInput, siteTag, 1);
  await click("保存规则");
  await until(closed, "mixed form closed after update");
  const updatedValues = [createdValues[0], `geosite:${siteTag}`, ...createdValues.slice(3)];
  await row(100, updatedValues.join(", "));
  const record = await receipt();
  assert.deepEqual(record.mixedBindings["100"], binding);
  const saved = writes(record);
  assert.deepEqual(saved.map(({ method, status }) => [method, status]), [
    ["POST", 200], ["PUT", 400], ["PUT", 200],
  ]);
  assert.deepEqual(record.unexpected, []);
  for (const call of [saved[0], saved[2]]) {
    assert(record.calls.slice(record.calls.indexOf(call) + 1).some(({ method, path, status }) =>
      method === "GET" && path === rulePath && status === 200));
  }
  await writeFile(join(out, `chrome-${width}.json`), JSON.stringify({
    width, height: 900, version, ...geometry, preview, cancelWrites: 0, ...record,
  }, null, 2));
  console.log(`Chrome ${width}px: mixed rows, grouped preview, POST/PUT 200/400/200 and readback passed`);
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
  const current = (selector, index = 0) => run((s, i) => document.querySelectorAll(s)[i]?.value, selector, index);
  const fill = (selector, text, index = 0) => run((s, text, i) => {
    const el = document.querySelectorAll(s)[i];
    el.scrollIntoView({ block: "nearest" });
    el.focus();
    el.value = text;
    el.dispatchEvent(new Event(el.tagName === "SELECT" ? "change" : "input", { bubbles: true }));
  }, selector, text, index);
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
  const ruleAction = async (label) => {
    await until(() => run(() => !!document.getElementById("rule-list-actions")), "rules page");
    const menu = await run(() => {
      const opener = document.querySelector('button[aria-label="展开规则操作"]');
      opener?.click();
      return !!opener;
    });
    await click(label, "#rule-list-actions");
    return menu;
  };
  const open = async () => {
    await ruleAction("GEO 规则");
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
  if (sharing) {
    await exerciseSharing({ base, width, version, run, receipt, row, ruleAction, click, fill, snapshot });
    return;
  }
  if (mixed) {
    await exerciseMixed({ width, version, run, receipt, row, ruleAction, click, fill, current, check, snapshot, writes });
    return;
  }
  if (strategy) {
    await exerciseStrategy({
      width, version, out, dialog, run, until, receipt, row, click, fill,
      current, check, snapshot,
    });
    return;
  }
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
  if (!out || (mode && !sharing && !mixed && !strategy)) throw new Error("Usage from desktop/: node test/support/geo_rule_chrome.cjs <chrome.exe> <dart.exe> <static-dir> <evidence-dir> [--sharing|--mixed|--strategy]");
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
    if (sharing) {
      // Exercise Vue's clipboard call without touching the system clipboard.
      await cdp.send("Page.addScriptToEvaluateOnNewDocument", { source: `
        window.fixtureCopies = [];
        Object.defineProperty(navigator, 'clipboard', {
          value: { writeText: async text => { window.fixtureCopies.push(text); } },
        });
      ` });
    }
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
