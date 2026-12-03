<script setup lang="ts">
defineProps<{ tone: "checking" | "good" | "mid" | "bad" | "offline" }>();
</script>

<template>
  <span class="aw-access-race" :data-tone="tone" aria-hidden="true">
    <span v-if="tone !== 'checking'" class="aw-access-runner">
      <span class="aw-access-art" />
    </span>
  </span>
</template>

<style scoped>
.aw-access-race {
  --frame-width: 63px;
  --frame-height: 42px;
  --columns: 8;
  --rows: 4;
  --forward: 1;
  --distance: 0%;
  position: relative;
  display: block;
  inline-size: 100%;
  min-inline-size: 0;
  block-size: var(--frame-height);
  overflow: hidden;
  pointer-events: none;
}

.aw-access-race:dir(rtl) {
  --forward: -1;
}

.aw-access-race:not([data-tone="checking"], [data-tone="offline"])::before {
  position: absolute;
  inset-inline: 0;
  inset-block-end: 2px;
  block-size: 1px;
  background: var(--border-light);
  content: "";
}

.aw-access-runner {
  /* Percentages use the travel range with room for a full frame at the end. */
  position: absolute;
  inset-block-end: 0;
  inset-inline: 0 var(--frame-width);
  block-size: var(--frame-height);
  transform: translateX(calc(var(--forward) * var(--distance)));
}

.aw-access-art {
  /* The desktop build rasterizes the same 8 × 4 vector atlas. */
  position: absolute;
  inset-inline-start: 0;
  inset-block-end: 0;
  inline-size: var(--frame-width);
  block-size: var(--frame-height);
  background-image: url("../../../../packages/ackwrap_ui/assets/dashboard/access-race.svg");
  background-repeat: no-repeat;
  background-size: calc(var(--columns) * var(--frame-width))
    calc(var(--rows) * var(--frame-height));
  background-position: 0 calc(-1 * var(--row) * var(--frame-height));
}

.aw-access-race:dir(rtl) .aw-access-art {
  transform: scaleX(-1);
}

.aw-access-race[data-tone="good"] {
  --row: 0;
  --distance: 100%;
  --travel-duration: 420ms;
  --gait-duration: 320ms;
}

.aw-access-race[data-tone="mid"] {
  --row: 1;
  --distance: 50%;
  --travel-duration: 640ms;
  --gait-duration: 480ms;
}

.aw-access-race[data-tone="bad"] {
  --row: 2;
  --distance: 25%;
  --travel-duration: 940ms;
  --gait-duration: 800ms;
}

.aw-access-race[data-tone="offline"] {
  --row: 3;
  --gait-duration: 2400ms;
}

@media (prefers-reduced-motion: no-preference) {
  .aw-access-race:not([data-tone="offline"]) .aw-access-runner {
    animation: aw-access-travel var(--travel-duration) ease-out;
  }

  .aw-access-art {
    animation: aw-access-gait var(--gait-duration)
      steps(var(--columns), jump-none) infinite;
  }
}

@keyframes aw-access-travel {
  from {
    transform: translateX(0);
  }
}

@keyframes aw-access-gait {
  to {
    background-position-x: calc((1 - var(--columns)) * var(--frame-width));
  }
}
</style>
