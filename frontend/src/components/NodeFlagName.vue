<script setup lang="ts">
import { translate } from "@/services/i18n";
import RegionEmoji from "@/components/ui/RegionEmoji.vue";

withDefaults(
  defineProps<{
    name?: string;
    flag?: string;
    fallback?: string;
  }>(),
  { name: "", flag: "", fallback: translate("(未命名节点)") },
);
</script>

<template>
  <span class="inline-flex min-w-0 items-center gap-1.5" :title="name">
    <RegionEmoji v-if="flag" :emoji="flag" class="size-4" />
    <span class="truncate"
      ><slot>{{ name || fallback }}</slot></span
    >
  </span>
</template>
