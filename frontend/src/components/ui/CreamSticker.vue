<script setup lang="ts">
import { inject, type Ref } from "vue";
import sheet from "@/assets/cream-stickers.svg?url";

const light = inject<Ref<boolean>>("ackwrap-light-theme");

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
</script>

<template>
  <svg
    v-if="light"
    aria-hidden="true"
    focusable="false"
    class="aw-cream-sticker"
    :viewBox="views[kind]"
    :preserveAspectRatio="kind === 'cat-badge' ? 'none' : undefined"
  >
    <use :href="`${sheet}#${kind}`" />
  </svg>
</template>
