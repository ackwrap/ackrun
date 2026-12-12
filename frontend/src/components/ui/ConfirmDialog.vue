<script setup lang="ts">
import { translate } from "@/services/i18n";
import { ref, watch } from "vue";
withDefaults(
  defineProps<{
    open: boolean;
    title: string;
    message: string;
    confirmText?: string;
    cancelText?: string;
    danger?: boolean;
    showCancel?: boolean;
    aboveModal?: boolean;
  }>(),
  {
    confirmText: translate("确认"),
    cancelText: translate("取消"),
    showCancel: true,
  },
);
defineEmits<{ confirm: []; cancel: [] }>();
const panel = ref<HTMLElement | null>(null);
watch(
  panel,
  (element, _, onCleanup) => {
    if (!element) return;
    const previous = document.activeElement;
    element.querySelector("button")?.focus({ preventScroll: true });
    onCleanup(() => {
      if (previous instanceof HTMLElement && previous.isConnected)
        previous.focus({ preventScroll: true });
    });
  },
  { flush: "post" },
);

function cycleFocus() {
  const buttons = panel.value?.querySelectorAll("button");
  if (!buttons?.length) return;
  const [first, second] = buttons;
  (document.activeElement === first && second ? second : first).focus();
}
</script>
<template>
  <Teleport to="body">
    <div
      v-if="open"
      class="aw-modal-backdrop items-end p-0 sm:items-center sm:p-4"
      :class="aboveModal ? 'z-[1100]' : 'z-[80]'"
      role="alertdialog"
      aria-modal="true"
      :aria-label="title"
      @keydown.tab.stop.prevent="cycleFocus"
      @keydown.esc.stop.prevent="$emit('cancel')"
      @mousedown.self.prevent
    >
      <div
        ref="panel"
        class="aw-modal-panel max-h-[92dvh] w-full max-w-none overflow-y-auto rounded-t-[20px] rounded-b-none [overflow-wrap:anywhere] sm:max-w-md sm:rounded-[var(--radius-xl)]"
      >
        <div
          class="mx-auto mt-2 h-1 w-10 rounded-full bg-[var(--border-default)] sm:hidden"
          aria-hidden="true"
        />
        <div class="border-b border-[var(--border-default)] px-5 py-4">
          <h3 class="text-base font-semibold">{{ title }}</h3>
          <p class="mt-2 text-sm text-[var(--text-secondary)]">{{ message }}</p>
        </div>
        <div
          class="flex gap-2 px-5 pb-[max(1rem,env(safe-area-inset-bottom,0px))] pt-3.5 sm:justify-end sm:py-4"
        >
          <button
            v-if="showCancel"
            class="aw-confirm-cancel min-h-11 flex-1 sm:min-h-0 sm:flex-none"
            @click="$emit('cancel')"
          >
            {{ cancelText }}</button
          ><button
            class="min-h-11 flex-1 sm:min-h-0 sm:flex-none"
            :class="danger ? 'aw-confirm-danger' : 'aw-confirm-primary'"
            @click="$emit('confirm')"
          >
            {{ confirmText }}
          </button>
        </div>
      </div>
    </div>
  </Teleport>
</template>
