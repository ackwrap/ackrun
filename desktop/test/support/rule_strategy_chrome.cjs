const assert = require("node:assert/strict");
const { writeFile } = require("node:fs/promises");
const { join } = require("node:path");

module.exports = async function exerciseStrategy({
  width, version, out, dialog, run, until, receipt, row, click, fill, current,
  check, snapshot,
}) {
  const kind = `${dialog} select:has(option[value="urltest"])`;
  const source = `${dialog} select:has(option[value="node_groups_and_nodes"])`;
  const tolerance = `${dialog} input[type="number"]`;
  const search = `${dialog} input[placeholder="搜索节点组"]`;
  const picker = `${dialog}:has(input[placeholder="搜索节点名称"])`;
  const radio = name => `${picker} input[aria-label="选择 合成节点${name}"]`;
  const mutations = ({ calls }) => calls.filter(c => c.method !== "GET" && !c.readOnly);
  const close = () => until(() => run(d => !document.querySelector(d), dialog), "strategy dialog closes");
  const selection = label => run((d, text) => {
    const input = [...document.querySelectorAll(`${d} label`)]
      .find(el => el.textContent.includes(text) && el.querySelector('input[type="checkbox"]'))
      ?.querySelector('input[type="checkbox"]');
    return input ? [input.checked, input.disabled] : null;
  }, dialog, label);
  const open = async (id, ready = kind) => {
    await click("编辑策略", `[data-sort-id="${id}"]`);
    await until(() => run(sel => !!document.querySelector(sel), ready), "loaded strategy");
  };
  const hasDialogText = text => run((d, t) => document.querySelector(d)?.textContent.includes(t), dialog, text);
  const cancel = async () => {
    await click("取消");
    await close();
  };
  const selectNode = async label => {
    await click("手动选择节点（已选择 1 个）");
    await until(() => run(s => !!document.querySelector(s), radio(label)), "device picker");
    assert.equal(await run(s => document.querySelector(s).checked, radio(label)), true);
  };
  const closePicker = async () => {
    await run(s => document.querySelector(s).querySelector('button[aria-label="关闭"]')?.click(), picker);
    await until(() => run(s => !document.querySelector(s), picker), "device picker closes");
  };

  await row(31, "合成业务代理规则");
  const before = (await receipt()).rules;
  assert.equal(await run(() => document.querySelector('[data-sort-id="34"]').textContent.includes("编辑策略")), false);
  await open(31);
  const geometry = await run((d, k, s) => ({
    dialogWidth: document.querySelector(`${d} .aw-dialog`).getBoundingClientRect().width,
    fieldsInline: document.querySelector(s).getBoundingClientRect().left >
      document.querySelector(k).getBoundingClientRect().right,
  }), dialog, kind, source);
  assert.equal(geometry.dialogWidth, width >= 640 ? 760 : width - 32);
  assert.equal(geometry.fieldsInline, width >= 768);
  assert.deepEqual(await selection("合成节点组"), [true, false]);
  assert.deepEqual(await selection("全球直连"), [true, false]);
  await snapshot();
  await fill(source, "manual");
  await cancel();
  assert.deepEqual(mutations(await receipt()), []);

  await open(31);
  assert.equal(await current(source), "node_groups");
  await fill(kind, "urltest");
  assert.deepEqual(await selection("全球直连"), [false, true]);
  assert.equal(await current(tolerance), "160");
  await fill(source, "node_groups_and_nodes");
  await check("启用此代理策略");
  await fill(search, "备选");
  assert.equal(await selection("合成节点组"), null);
  await click("全选当前");
  assert.deepEqual(await selection("合成备选节点组"), [true, false]);
  await fill(tolerance, "333");
  await click("保存");
  await until(() => hasDialogText("策略保存失败"), "rejected update");
  assert.equal(await current(tolerance), "333");
  assert.equal((await receipt()).collections[0].tolerance, 160);
  assert.deepEqual(await selection("合成备选节点组"), [true, false]);
  assert.deepEqual(await selection("启用此代理策略"), [false, false]);
  await fill(tolerance, "175");
  await click("保存");
  await close();
  await open(31);
  assert.equal(await current(tolerance), "175");
  assert.deepEqual(await selection("合成备选节点组"), [true, false]);
  assert.deepEqual(await selection("启用此代理策略"), [false, false]);
  await cancel();

  await open(32, `${dialog} button`);
  await until(() => hasDialogText("为设备选择一个固定代理节点"), "device strategy form");
  assert.equal(await current(kind), undefined);
  assert.equal(await current(source), undefined);
  await selectNode("甲");
  await run(sel => document.querySelector(sel).click(), radio("乙"));
  assert.equal(await run(sel => document.querySelector(sel).checked, radio("乙")), true);
  await click("选择", `${picker} tr:has(input[aria-label="选择 合成节点乙"])`);
  await until(() => run(s => !document.querySelector(s), picker), "picked one device node");
  assert.equal(mutations(await receipt()).length, 2);
  await click("保存");
  await close();
  await open(32, `${dialog} button`);
  await selectNode("乙");
  await closePicker();
  await cancel();

  await open(33);
  assert.equal(await hasDialogText("配置代理策略"), true);
  assert.equal(await run(d => [...document.querySelectorAll(`${d} footer button`)]
    .find(b => b.textContent.trim() === "保存").disabled, dialog), true);
  await check("全球直连");
  await click("保存");
  await close();
  await open(33);
  assert.equal(await hasDialogText("编辑代理策略"), true);
  assert.deepEqual(await selection("全球直连"), [true, false]);
  await cancel();

  const record = await receipt();
  assert.deepEqual(record.unexpected, []);
  assert.deepEqual(record.rules, before);
  assert.deepEqual(mutations(record).map(c => [c.method, c.path, c.status]), [
    ["PUT", "/api/v1/collections/81", 400],
    ["PUT", "/api/v1/collections/81", 200],
    ["PUT", "/api/v1/collections/82", 200],
    ["POST", "/api/v1/collections", 200],
  ]);
  await writeFile(join(out, `chrome-${width}.json`), JSON.stringify({
    width, height: 900, version, ...geometry, cancelWrites: 0, ...record,
  }, null, 2));
  console.log(`Chrome ${width}px: existing update 400/200, device single-node update and first strategy bind passed`);
};
