<script setup lang="ts">
import { ref } from "vue";
import { ChevronDown } from "lucide-vue-next";
import { narrowViewportQuery } from "@/composables/useNarrowViewport";
import { translate } from "@/services/i18n";

defineProps<{ label: string }>();
const expanded = ref(false);

function toggleTitle(event: MouseEvent) {
  const target = event.target;
  if (
    target instanceof Element &&
    target.closest(".aw-mobile-name") &&
    !target.closest("button, a, input, label") &&
    window.matchMedia(narrowViewportQuery).matches
  ) {
    expanded.value = !expanded.value;
  }
}
</script>

<template>
  <tr :class="{ 'aw-row-open': expanded }" @click="toggleTitle">
    <slot />
    <td class="aw-row-toggle">
      <button
        type="button"
        class="focus-ring grid size-9 place-items-center rounded-full"
        :aria-label="`${translate(expanded ? '收起' : '展开')} ${label}`"
        :aria-expanded="expanded"
        @click="expanded = !expanded"
      >
        <ChevronDown :size="16" :class="{ 'rotate-180': expanded }" />
      </button>
    </td>
  </tr>
</template>
