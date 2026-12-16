<script setup lang="ts">
import { Layers } from "lucide-vue-next";
import Modal from "@/components/ui/Modal.vue";
import { translate } from "@/services/i18n";

defineProps<{
  inline: boolean;
  open: boolean;
  saving: boolean;
  count: number;
}>();
const emit = defineEmits<{ close: [] }>();
</script>

<template>
  <div v-if="inline" class="aw-proxy-inline space-y-3">
    <slot name="toolbar" />
    <slot />
  </div>
  <Modal
    v-else
    :open="open"
    :title="translate('策略组')"
    :width="1260"
    :closable="!saving"
    :close-on-backdrop="!saving"
    @close="emit('close')"
  >
    <template #title>
      <span class="flex items-center gap-2">
        <Layers :size="18" class="text-[var(--color-primary)]" />
        <span>{{ translate("策略组") }}</span>
        <span
          class="rounded-full bg-[var(--bg-inset)] px-2 py-0.5 text-xs font-medium tabular-nums text-[var(--text-secondary)]"
        >
          {{ count }}
        </span>
      </span>
    </template>
    <template #toolbar>
      <slot name="toolbar" />
    </template>
    <slot />
  </Modal>
</template>
