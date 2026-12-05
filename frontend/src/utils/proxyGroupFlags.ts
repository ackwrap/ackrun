import atlas from "../../../packages/ackwrap_ui/assets/flags/regions.png";
import regionNames from "../../../packages/ackwrap_ui/assets/flags/region-names.json";

const regionByLabel = new Map<string, string>(
  Object.entries(regionNames).flatMap(([code, labels]) =>
    labels.map((label) => [label, code] as const),
  ),
);
const atlasRegions = new Set(Object.keys(regionNames));

export function proxyGroupRegion(name: string): string | undefined {
  for (const [emoji] of name.matchAll(/\p{Regional_Indicator}{2}/gu)) {
    const code = String.fromCharCode(
      ...Array.from(emoji, (char) => char.codePointAt(0)! - 0x1f1e6 + 65),
    );
    if (atlasRegions.has(code)) return code;
  }
  const label = name
    .trim()
    .replace(
      /(?:节点|節點|流媒[体體]|串流|\s+(?:nodes?|proxies|streaming))$/i,
      "",
    )
    .trim()
    .toLowerCase();
  return regionByLabel.get(label);
}

export function proxyGroupFlagStyle(code: string) {
  const x = ((code.charCodeAt(0) - 65) / 25) * 100;
  const y = ((code.charCodeAt(1) - 65) / 25) * 100;
  return {
    backgroundImage: `url("${atlas}")`,
    backgroundPosition: `${x}% ${y}%`,
    backgroundSize: "2600% 2600%",
  };
}
