<script setup lang="ts">
import { ref, watch } from "vue";
import { translate } from "@/services/i18n";
import { hasNativeMobileShell } from "@/services/mobileBridge";
import { getFlagImageURL } from "@/utils/nodeFlags";

const props = withDefaults(
  defineProps<{
    name?: string;
    flag?: string;
    fallback?: string;
  }>(),
  { name: "", flag: "", fallback: translate("(未命名节点)") },
);

const useNativeEmoji = hasNativeMobileShell();
const imgFailed = ref(false);
watch(
  () => props.flag,
  () => {
    imgFailed.value = false;
  },
);
</script>

<template>
  <span class="inline-flex min-w-0 items-center gap-1.5" :title="name">
    <span
      v-if="flag && (useNativeEmoji || imgFailed)"
      class="inline-flex h-4 w-4 shrink-0 items-center justify-center text-[15px] leading-none"
      aria-hidden="true"
      >{{ flag }}</span
    >
    <img
      v-else-if="flag"
      :src="getFlagImageURL(flag)"
      :alt="flag"
      class="h-4 w-4 shrink-0"
      @error="imgFailed = true"
    />
    <span class="truncate"
      ><slot>{{ name || fallback }}</slot></span
    >
  </span>
</template>
