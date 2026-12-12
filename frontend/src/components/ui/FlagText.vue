<script setup lang="ts">
import { computed, reactive } from "vue";
import { hasNativeMobileShell } from "@/services/mobileBridge";
import { getFlagImageURL } from "@/utils/nodeFlags";

const props = defineProps<{ text: string }>();
const useNativeEmoji = hasNativeMobileShell();
const failed = reactive<Record<string, boolean>>({});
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
      <img
        v-if="part.flag && !useNativeEmoji && !failed[part.text]"
        :src="getFlagImageURL(part.text)"
        :alt="part.text"
        class="inline-block h-[1em] w-[1em] align-[-0.125em] object-contain"
        @error="failed[part.text] = true"
      />
      <template v-else>{{ part.text }}</template>
    </template>
  </span>
</template>
