<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref } from "vue";
import { X } from "lucide-vue-next";
import { translate } from "@/services/i18n";

const props = defineProps<{
  anchor: HTMLElement;
  title: string;
}>();
const emit = defineEmits<{ close: [] }>();
const dialog = ref<HTMLDialogElement>();

// Android sends Escape directly to window. Don't let it close the parent form.
function escape(event: KeyboardEvent) {
  if (event.key !== "Escape" || event.isComposing) return;
  event.preventDefault();
  event.stopImmediatePropagation();
  emit("close");
}

// A refresh can hide or remove the field while its sheet is open.
const resize = new ResizeObserver(([entry]) => {
  if (!entry.contentRect.width || !entry.contentRect.height) emit("close");
});
onMounted(() => {
  resize.observe(props.anchor);
  window.addEventListener("keydown", escape, true);
  dialog.value?.showModal();
});
onBeforeUnmount(() => {
  resize.disconnect();
  window.removeEventListener("keydown", escape, true);
  dialog.value?.close();
});
</script>

<template>
  <Teleport to="body">
    <dialog
      ref="dialog"
      class="aw-picker fixed inset-0 m-0 size-full max-h-none max-w-none overflow-hidden overscroll-contain border-0 bg-transparent p-0 text-[var(--text-primary)]"
      :aria-label="title"
      @click.self="emit('close')"
      @cancel.prevent="emit('close')"
    >
      <div
        class="picker-panel absolute inset-x-0 bottom-0 mx-auto flex max-h-[82dvh] w-full max-w-xl flex-col rounded-t-[22px] border border-b-0 border-[var(--border-default)] bg-[var(--bg-elevated)] shadow-[var(--shadow-xl)]"
      >
        <header
          class="mb-1.5 flex shrink-0 items-center justify-between gap-3 border-b border-[var(--border-light)] pt-1 pb-2 pl-2.5"
        >
          <h3 class="min-w-0 truncate text-base font-semibold">{{ title }}</h3>
          <button
            type="button"
            class="aw-modal-close grid size-10 shrink-0 place-items-center"
            :aria-label="translate('关闭')"
            @click="emit('close')"
          >
            <X :size="18" />
          </button>
        </header>
        <slot />
      </div>
    </dialog>
  </Teleport>
</template>

<style scoped>
.aw-picker::backdrop {
  background: var(--bg-overlay);
}
.picker-panel {
  padding: 6px 12px max(14px, env(safe-area-inset-bottom));
  font-size: 0.9375rem;
  animation: picker-in 150ms ease-out;
}
@keyframes picker-in {
  from {
    opacity: 0;
    transform: translateY(24px);
  }
}
@media (prefers-reduced-motion: reduce) {
  .picker-panel {
    animation: none;
  }
}
</style>
