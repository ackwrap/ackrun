<script setup lang="ts">
import { translate } from "@/services/i18n";
import { ArrowDown, ArrowUp } from "lucide-vue-next";

defineProps<{ upDisabled?: boolean; downDisabled?: boolean }>();
defineEmits<{ up: []; down: [] }>();
</script>

<template>
  <div class="flex items-center gap-1.5">
    <button
      type="button"
      class="aw-action-button aw-action-neutral !h-7 !w-7 !px-0"
      :disabled="upDisabled"
      :title="translate('上移')"
      @click="$emit('up')"
    >
      <ArrowUp :size="13" />
    </button>
    <button
      type="button"
      class="aw-action-button aw-action-neutral !h-7 !w-7 !px-0"
      :disabled="downDisabled"
      :title="translate('下移')"
      @click="$emit('down')"
    >
      <ArrowDown :size="13" />
    </button>
  </div>
</template>
