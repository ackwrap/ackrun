import regions from "../../../packages/ackwrap_ui/assets/flags/region-names.json" with { type: "json" };

export const defaultFlag = "🇺🇳";

// The shared 26 x 26 atlas uses the first regional indicator for the
// column and the second for the row. A CSS background has 25 steps per axis.
export function flagPosition(emoji: string) {
  if (!/^\p{Regional_Indicator}{2}$/u.test(emoji)) return "";
  const [x, y] = Array.from(emoji, (char) => char.codePointAt(0)! - 0x1f1e6);
  const code = String.fromCharCode(65 + x, 65 + y);
  return code in regions ? `${x * 4}% ${y * 4}%` : "";
}
