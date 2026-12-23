import assert from "node:assert/strict";
import test from "node:test";
import { monitorInstall } from "../src/pages/settings/appUpdateMonitor.ts";

const idle = { updating: false, current_version: "1.6.3" };
const running = { ...idle, updating: true };
const installed = { ...idle, current_version: "1.6.4" };

function watch(t, read, overrides = {}) {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const results = [];
  const submit = t.mock.fn(async () => ({
    version: "1.6.4",
    message: "accepted",
  }));
  const stop = monitorInstall({
    initial: "1.6.3",
    target: "1.6.4",
    mobile: false,
    submit,
    rejected: () => false,
    read,
    progress() {},
    accepted() {},
    finish: (result) => results.push(result),
    ...overrides,
  });
  t.after(stop);
  return { stop, results, submit };
}

async function advance(t, polls) {
  for (let i = 0; i < polls; i++) {
    t.mock.timers.tick(3000);
    await Promise.resolve();
  }
}

test("a slow restart polls past 90 seconds and reloads only once after the lock clears", async (t) => {
  let current = running;
  const { results, submit } = watch(t, async () => current);
  await advance(t, 35);
  current = { ...installed, updating: true };
  await advance(t, 2);
  current = idle;
  await advance(t, 1);
  assert.deepEqual(results, []);
  current = installed;
  await advance(t, 5);
  assert.deepEqual(results, [{ kind: "installed" }]);
  assert.equal(submit.mock.callCount(), 1);
});

test("lost POST and offline status reads do not lose the target or resubmit", async (t) => {
  const submit = t.mock.fn(async () => {
    throw new TypeError("offline");
  });
  const states = [null, idle, running, null, installed];
  const { results } = watch(
    t,
    async () => {
      const current = states.shift();
      if (!current) throw new TypeError("offline");
      return current;
    },
    { submit },
  );
  await advance(t, 6);
  assert.deepEqual(results, [{ kind: "installed" }]);
  assert.equal(submit.mock.callCount(), 1);
});

test("lost request followed by repeated idle results releases the UI without resubmitting", async (t) => {
  const submit = t.mock.fn(async () => {
    throw new TypeError("lost");
  });
  const { results } = watch(t, async () => idle, { submit });
  await advance(t, 41);
  assert.deepEqual(results, [{ kind: "unconfirmed" }]);
  assert.equal(submit.mock.callCount(), 1);
});

test("a resumed install observes version changes without submitting", async (t) => {
  const { results, submit } = watch(t, async () => installed, {
    target: "",
    submit: undefined,
  });
  await advance(t, 2);
  assert.deepEqual(results, [{ kind: "installed" }]);
  assert.equal(submit.mock.callCount(), 0);
});

test("an explicit installer failure takes precedence over a matching version", async (t) => {
  const { results } = watch(t, async () => ({
    ...installed,
    update_error: "rollback",
  }));
  await advance(t, 2);
  assert.deepEqual(results, [{ kind: "failed", message: "rollback" }]);
});

test("a rejected install does not leave a polling loop", async (t) => {
  const read = t.mock.fn(async () => idle);
  const { results } = watch(t, read, {
    submit: async () => {
      throw new Error("unsupported");
    },
    rejected: () => true,
  });
  await Promise.resolve();
  await advance(t, 4);
  assert.equal(read.mock.callCount(), 0);
  assert.deepEqual(results, [{ kind: "failed", message: "unsupported" }]);
});

test("mobile handoff does not reload the page", async (t) => {
  const { results } = watch(t, async () => idle, { mobile: true });
  await advance(t, 3);
  assert.deepEqual(results, [{ kind: "handoff" }]);
});

test("disposing the panel aborts a pending read and ignores a late response", async (t) => {
  let finish, signal;
  const { stop, results } = watch(t, (s) => {
    signal = s;
    return new Promise((resolve) => {
      finish = resolve;
    });
  });
  await advance(t, 1);
  stop();
  assert.equal(signal.aborted, true);
  finish(installed);
  await advance(t, 3);
  assert.deepEqual(results, []);
});
