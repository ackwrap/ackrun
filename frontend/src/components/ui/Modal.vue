<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, nextTick, onBeforeUnmount, ref, watch } from "vue";
import { X } from "lucide-vue-next";
const p = withDefaults(
  defineProps<{
    open: boolean;
    title: string;
    width?: number;
    size?: "sm" | "md" | "lg" | "xl";
    closable?: boolean;
    closeOnBackdrop?: boolean;
    closeOnEscape?: boolean;
  }>(),
  {
    size: "md",
    closable: true,
    closeOnBackdrop: true,
    closeOnEscape: true,
  },
);
const emit = defineEmits<{ close: [] }>();
const panel = ref<HTMLElement | null>(null);
let previousFocus: HTMLElement | null = null;
let backdropPointerId: number | null = null;
const maxWidth = computed(
  () => p.width || { sm: 420, md: 520, lg: 760, xl: 1120 }[p.size],
);
const focusableSelector =
  'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])';
const isPrimaryBackdropEvent = (e: PointerEvent) =>
  e.isPrimary && e.button === 0 && e.target === e.currentTarget;
const beginBackdropPress = (e: PointerEvent) => {
  if (backdropPointerId === null && isPrimaryBackdropEvent(e)) {
    backdropPointerId = e.pointerId;
  }
};
const endBackdropPress = (e: PointerEvent) => {
  if (e.pointerId !== backdropPointerId) return;
  const backdrop = e.currentTarget;
  const releasedOnBackdrop =
    backdrop instanceof Element &&
    document.elementFromPoint(e.clientX, e.clientY) === backdrop;
  const shouldClose = e.isPrimary && e.button === 0 && releasedOnBackdrop;
  backdropPointerId = null;
  if (shouldClose && p.closable && p.closeOnBackdrop) emit("close");
};
const cancelBackdropPress = (e: PointerEvent) => {
  if (e.pointerId === backdropPointerId) backdropPointerId = null;
};
const key = (e: KeyboardEvent) => {
  // Only the focused dialog owns Escape and Tab when panels are stacked.
  const owner =
    e.target instanceof Element
      ? e.target.closest('dialog[open], [aria-modal="true"]')
      : null;
  if (owner && owner !== panel.value?.parentElement) return;
  if (e.key === "Escape" && p.closable && p.closeOnEscape) {
    emit("close");
    return;
  }
  if (e.key !== "Tab" || !panel.value) return;
  const focusable = Array.from(
    panel.value.querySelectorAll<HTMLElement>(focusableSelector),
  );
  if (!focusable.length) {
    e.preventDefault();
    panel.value.focus();
    return;
  }
  const first = focusable[0];
  const last = focusable[focusable.length - 1];
  if (e.shiftKey && document.activeElement === first) {
    e.preventDefault();
    last.focus();
  } else if (!e.shiftKey && document.activeElement === last) {
    e.preventDefault();
    first.focus();
  }
};
watch(
  () => p.open,
  (v) => {
    document.body.style.overflow = v ? "hidden" : "";
    backdropPointerId = null;
    if (v) {
      previousFocus = document.activeElement as HTMLElement | null;
      document.addEventListener("keydown", key);
      void nextTick(() => {
        const first =
          panel.value?.querySelector<HTMLElement>(focusableSelector);
        (first || panel.value)?.focus();
      });
    } else {
      document.removeEventListener("keydown", key);
      previousFocus?.focus();
      previousFocus = null;
    }
  },
  { immediate: true },
);
onBeforeUnmount(() => {
  document.body.style.overflow = "";
  document.removeEventListener("keydown", key);
  previousFocus?.focus();
});
</script>
<template>
  <Teleport to="body">
    <div
      v-if="open"
      class="fixed inset-0 z-[var(--z-modal)] flex items-end justify-center bg-[var(--bg-overlay)] p-0 sm:items-center sm:p-4"
      role="dialog"
      aria-modal="true"
      :aria-label="title"
      @pointerdown.capture="beginBackdropPress"
      @pointerup.capture="endBackdropPress"
      @pointercancel.capture="cancelBackdropPress"
    >
      <div
        ref="panel"
        tabindex="-1"
        class="aw-dialog relative flex max-h-[92dvh] w-full flex-col overflow-hidden rounded-t-[20px] rounded-b-none border border-b-0 border-[var(--border-default)] bg-[var(--bg-elevated)] shadow-[var(--shadow-xl)] sm:max-h-[calc(100dvh-2rem)] sm:rounded-[var(--radius-xl)] sm:border-b"
        :style="{ maxWidth: `${maxWidth}px` }"
        @click.stop
      >
        <div
          class="mx-auto mt-2 h-1 w-10 shrink-0 rounded-full bg-[var(--border-default)] sm:hidden"
          aria-hidden="true"
        />
        <header
          class="flex shrink-0 items-center justify-between border-b border-[var(--border-light)] px-4 py-3 sm:px-6 sm:py-4"
        >
          <h3 class="text-base font-semibold">
            <slot name="title">{{ title }}</slot>
          </h3>
          <div class="flex items-center gap-2">
            <slot name="actions" />
            <button
              v-if="closable"
              class="aw-modal-close inline-flex h-10 w-10 items-center justify-center p-0 sm:h-8 sm:w-8"
              :aria-label="translate('关闭')"
              @click="$emit('close')"
            >
              <X :size="16" />
            </button>
          </div>
        </header>
        <slot name="toolbar" />
        <div
          class="min-h-0 overflow-y-auto px-4 sm:px-6 sm:pb-4"
          :class="[
            $slots.toolbar ? 'pt-3' : 'pt-3.5 sm:pt-4',
            $slots.footer
              ? 'pb-3.5'
              : 'pb-[max(1rem,env(safe-area-inset-bottom,0px))]',
          ]"
        >
          <slot />
        </div>
        <footer
          v-if="$slots.footer"
          class="flex shrink-0 justify-end gap-2 border-t border-[var(--border-light)] px-4 pb-[max(0.875rem,env(safe-area-inset-bottom,0px))] pt-3 sm:px-6 sm:py-4"
        >
          <slot name="footer" />
        </footer>
      </div>
    </div>
  </Teleport>
</template>
