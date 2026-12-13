import test from "node:test";
import assert from "node:assert/strict";
import { defaultFlag, flagPosition } from "../src/utils/nodeFlags.ts";

test("local flag atlas uses first indicator for column and second for row", () => {
  assert.equal(flagPosition(defaultFlag), "80% 52%");
  assert.equal(flagPosition("🇯🇵"), "36% 60%");
  assert.equal(flagPosition("🇭🇰"), "28% 40%");
});

test("ordinary emoji, mixed names and unknown regions keep their text", () => {
  for (const text of ["", "🌍", "🇺🇳 Asia", "🇿🇿", "🇺"]) {
    assert.equal(flagPosition(text), "");
  }
});
