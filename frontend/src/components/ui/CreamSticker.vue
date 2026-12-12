<script lang="ts">
import sheetRaw from "@/assets/cream-stickers.svg?raw";

const SPRITE_HOST_ID = "aw-cream-sticker-defs";

function ensureStickerDefsMounted(): void {
  if (typeof document === "undefined") return;
  if (document.getElementById(SPRITE_HOST_ID)) return;
  const target = document.body || document.documentElement;
  if (!target) return;

  const defsMatch = sheetRaw.match(/<defs>[\s\S]*<\/defs>/);
  if (!defsMatch) return;

  const namespacedDefs = defsMatch[0]
    .replace(/\bid="([a-z-]+)"/g, 'id="aw-cs-$1"')
    .replace(/url\(#([a-z-]+)\)/g, "url(#aw-cs-$1)")
    .replace(/\bhref="#([a-z-]+)"/g, 'href="#aw-cs-$1"');

  const ns = "http://www.w3.org/2000/svg";
  const host = document.createElementNS(ns, "svg");
  host.setAttribute("id", SPRITE_HOST_ID);
  host.setAttribute("aria-hidden", "true");
  host.setAttribute("focusable", "false");
  host.setAttribute("width", "0");
  host.setAttribute("height", "0");
  host.setAttribute(
    "style",
    "position:absolute;width:0;height:0;overflow:hidden;pointer-events:none",
  );
  host.innerHTML = namespacedDefs;
  target.prepend(host);
}
</script>

<script setup lang="ts">
import { onBeforeMount } from "vue";

const views = {
  "sleeping-cat": "0 0 192 72",
  puppy: "0 0 98 80",
  squirrel: "0 0 88 84",
  "waving-cat": "0 0 96 84",
  panda: "0 0 88 76",
  paw: "0 0 48 45",
  bird: "0 0 51 51",
  "sidebar-sky": "0 0 142 78",
  sky: "0 0 308 70",
  rabbit: "0 0 76 75",
  bear: "0 0 78 78",
  "reaching-paw": "0 0 53 70",
  "cat-badge": "0 0 90 62",
  koala: "0 0 71 70",
  fish: "0 0 42 32",
  bag: "0 0 41 48",
};

defineProps<{ kind: keyof typeof views }>();

ensureStickerDefsMounted();
onBeforeMount(ensureStickerDefsMounted);
</script>

<template>
  <svg
    aria-hidden="true"
    focusable="false"
    class="aw-cream-sticker"
    :viewBox="views[kind]"
  >
    <use :href="`#aw-cs-${kind}`" />
  </svg>
</template>
