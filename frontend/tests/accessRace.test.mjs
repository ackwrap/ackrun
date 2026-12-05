import test from "node:test";
import assert from "node:assert/strict";
import {
  accessRaceDistance,
  resolveAccessRaceMotion,
} from "../src/utils/accessRace.ts";

test("accessRaceDistance decreases strictly as latency increases and stays continuous at tier edges", () => {
  const samples = [0, 20, 53, 99, 100, 194, 286, 300, 301, 567, 1000, 2000];
  let previous = Number.POSITIVE_INFINITY;
  for (const ms of samples) {
    const d = accessRaceDistance(ms);
    assert.ok(d > 0.06 && d <= 1, `distance out of range at ${ms}ms: ${d}`);
    assert.ok(d < previous, `expected ${ms}ms (${d}) < previous (${previous})`);
    previous = d;
  }

  assert.equal(accessRaceDistance(0), 1);
  assert.ok(Math.abs(accessRaceDistance(100) - 0.78) < 1e-12);
  assert.ok(Math.abs(accessRaceDistance(300) - 0.42) < 1e-12);
  assert.ok(accessRaceDistance(194) > accessRaceDistance(286));
});

test("resolveAccessRaceMotion derives proportional speeds and safe fallbacks", () => {
  assert.equal(resolveAccessRaceMotion("checking", 50), null);
  assert.deepEqual(resolveAccessRaceMotion("offline", 50), {
    distance: 0,
    travelMs: 1400,
    roadMs: 0,
  });

  const fast = resolveAccessRaceMotion("mid", 194);
  const slow = resolveAccessRaceMotion("mid", 286);
  assert.ok(fast && slow);
  assert.ok(fast.distance > slow.distance);
  assert.ok(fast.travelMs < slow.travelMs && slow.travelMs < 1000);
  assert.ok(fast.roadMs < slow.roadMs);

  const fallback = resolveAccessRaceMotion("good", null);
  assert.deepEqual(fallback, { distance: 1, travelMs: 460, roadMs: 720 });
});
