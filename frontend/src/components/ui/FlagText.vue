<script setup lang="ts">
import { computed } from "vue";
import RegionEmoji from "./RegionEmoji.vue";

const props = defineProps<{ text: string }>();
const parts = computed(() =>
  props.text.split(/(\p{Regional_Indicator}{2})/u).map((text) => ({
    text,
    flag: /^\p{Regional_Indicator}{2}$/u.test(text),
  })),
);
</script>

<template>
  <span>
    <template v-for="(part, index) in parts" :key="index">
      <RegionEmoji v-if="part.flag" :emoji="part.text" class="size-[1em]" />
      <template v-else>{{ part.text }}</template>
    </template>
  </span>
</template>
