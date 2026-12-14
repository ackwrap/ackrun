import test from "node:test";
import assert from "node:assert/strict";
import { dockFrames } from "../src/utils/dockMotion.ts";

// Interpolate like the browser for matching translate/scale lists. The ink
// uses the opposite order so its translation happens before its scale.
function sample(frames, time) {
  const end = frames.findIndex((frame) => frame.offset >= time);
  const a = frames[Math.max(0, end - 1)];
  const b = frames[end];
  const t = end ? (time - a.offset) / (b.offset - a.offset) : 0;
  const values = (frame) =>
    frame.transform.match(/-?[\d.]+(?:e[+-]?\d+)?/gi).map(Number);
  const next = values(b);
  return values(a).map((v, i) => v + (next[i] - v) * t);
}

test("dock retains its travel, maximum stretch, overshoot and resting bounds", () => {
  const { lens, ink } = dockFrames({ width: 70, height: 48 }, 70, 48, -210, 0);
  for (const frame of [...lens, ...ink])
    assert.deepEqual(Object.keys(frame).sort(), ["offset", "transform"]);
  assert.deepEqual(sample(lens, 0), [-210, 0, 1, 1]);
  assert.equal(sample(lens, 0.32)[2], 1.56);
  assert.ok(sample(lens, 0.52)[0] > 0);
  assert.deepEqual(sample(lens, 1), [0, 0, 1, 1]);
});

test("tinted artwork stays on the real labels even during interrupted slides", () => {
  for (const [width, dx, dy, stretch] of [
    [66, 280, 0, 1],
    [66, -139, 2, 1.56],
    [115, 12, -1, 1.3],
  ]) {
    const from = { width: width * stretch, height: stretch > 1 ? 53 : 48 };
    const { lens, ink } = dockFrames(from, width, 48, dx, dy);
    for (let ms = 0; ms <= 350; ms++) {
      const [x, y, sx, sy] = sample(lens, ms / 350);
      const [ix, iy, tx, ty] = sample(ink, ms / 350);
      // Worst case at the edges of the moving lens, relative to its centre.
      assert.ok(
        Math.abs(tx + x) + (Math.abs(ix * sx - 1) * width * sx) / 2 < 0.1,
      );
      assert.ok(Math.abs(ty + y) + Math.abs(iy * sy - 1) * 24 * sy < 0.1);
    }
  }
});
