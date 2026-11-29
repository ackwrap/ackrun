<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref, useId, watch } from "vue";
import { createSparklineTransition } from "@/utils/sparklineMotion";
const props = defineProps<{ samples: readonly number[] }>();
const path = ref<SVGPathElement | null>(null);
const area = ref<SVGPathElement | null>(null);
const gradient = useId();
const preference = window.matchMedia("(prefers-reduced-motion: reduce)");
const transition = createSparklineTransition(
  (value) => {
    path.value?.setAttribute("d", value);
    area.value?.setAttribute("d", value ? `${value} L 100 12 H 0 Z` : "");
  },
  {
    now: () => performance.now(),
    request: (callback) => requestAnimationFrame(callback),
    cancel: (id) => cancelAnimationFrame(id),
  },
);
function update(animate = true) {
  transition.set(
    props.samples,
    animate && !preference.matches && !document.hidden,
  );
}
function settle() {
  update(false);
}
watch(
  () => props.samples,
  () => update(),
);
onMounted(() => {
  update(false);
  preference.addEventListener("change", settle);
  document.addEventListener("visibilitychange", settle);
});
onBeforeUnmount(() => {
  transition.dispose();
  preference.removeEventListener("change", settle);
  document.removeEventListener("visibilitychange", settle);
});
</script>

<template>
  <svg
    class="rate-chart pointer-events-none absolute inset-x-0 bottom-0 h-10 w-full"
    viewBox="0 0 100 12"
    preserveAspectRatio="none"
    aria-hidden="true"
    focusable="false"
  >
    <defs>
      <linearGradient :id="gradient" x2="0" y2="1">
        <stop offset="0%" stop-color="currentColor" stop-opacity=".28" />
        <stop offset="100%" stop-color="currentColor" stop-opacity=".04" />
      </linearGradient>
    </defs>
    <path ref="area" :fill="`url(#${gradient})`" />
    <path
      ref="path"
      fill="none"
      stroke="currentColor"
      stroke-width="1.35"
      vector-effect="non-scaling-stroke"
      stroke-linejoin="round"
      stroke-linecap="round"
    />
  </svg>
</template>

<style scoped>
.rate-chart {
  color: var(--rate-color);
}
</style>
