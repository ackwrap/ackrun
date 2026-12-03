<script setup lang="ts">
import accessRaceSheet from "../../../../packages/ackwrap_ui/assets/dashboard/access-race.webp";

defineProps<{ tone: "checking" | "good" | "mid" | "bad" | "offline" }>();
</script>

<template>
  <span class="aw-access-race" :data-tone="tone" aria-hidden="true">
    <span v-if="tone !== 'checking'" class="aw-access-runner">
      <span class="aw-access-frame">
        <img
          :src="accessRaceSheet"
          class="aw-access-sheet"
          alt=""
          draggable="false"
          decoding="async"
        />
      </span>
    </span>
  </span>
</template>

<style scoped>
.aw-access-race {
  --frame-width: 92px;
  --frame-height: 42px;
  --columns: 4;
  --rows: 4;
  --forward: 1;
  --distance: 0%;
  --track-color: var(--border-light);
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
  block-size: 1.5px;
  border-radius: 999px;
  background: var(--track-color);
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

.aw-access-frame {
  position: absolute;
  inset-inline-start: 0;
  inset-block-end: 0;
  inline-size: var(--frame-width);
  block-size: var(--frame-height);
  overflow: hidden;
  transform: scaleX(var(--forward)) scale(var(--access-art-scale, 1));
  transform-origin: center bottom;
}

.aw-access-sheet {
  /* Shared 4 × 4 high-DPI WebP atlas rendered via compositor-only transform. */
  display: block;
  position: absolute;
  left: 0;
  top: calc(-1 * var(--row) * var(--frame-height));
  inline-size: calc(var(--columns) * var(--frame-width));
  max-inline-size: none;
  block-size: calc(var(--rows) * var(--frame-height));
  user-select: none;
}

.aw-access-race[data-tone="good"] {
  --row: 0;
  --distance: 100%;
  --travel-duration: 460ms;
  --gait-duration: 340ms;
  --track-color: color-mix(
    in srgb,
    var(--color-success) 34%,
    var(--border-light)
  );
}

.aw-access-race[data-tone="mid"] {
  --row: 1;
  --distance: 50%;
  --travel-duration: 680ms;
  --gait-duration: 480ms;
  --track-color: color-mix(
    in srgb,
    var(--color-warning) 34%,
    var(--border-light)
  );
}

.aw-access-race[data-tone="bad"] {
  --row: 2;
  --distance: 25%;
  --travel-duration: 960ms;
  --gait-duration: 760ms;
  --track-color: color-mix(
    in srgb,
    var(--color-error) 32%,
    var(--border-light)
  );
}

.aw-access-race[data-tone="offline"] {
  --row: 3;
  --gait-duration: 1400ms;
}

@media (prefers-reduced-motion: no-preference) {
  .aw-access-race:not([data-tone="offline"]) .aw-access-runner {
    animation: aw-access-travel var(--travel-duration) ease-out;
  }

  .aw-access-sheet {
    animation: aw-access-gait var(--gait-duration) steps(var(--columns), end)
      infinite;
  }
}

@keyframes aw-access-travel {
  from {
    transform: translateX(0);
  }
}

@keyframes aw-access-gait {
  from {
    transform: translateX(0);
  }

  to {
    transform: translateX(calc(-1 * var(--columns) * var(--frame-width)));
  }
}
</style>
