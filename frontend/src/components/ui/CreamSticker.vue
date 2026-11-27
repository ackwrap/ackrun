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
  >
    <use :href="`${sheet}#${kind}`" />
  </svg>
</template>
