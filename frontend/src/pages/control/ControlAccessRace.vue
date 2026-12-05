<script setup lang="ts">
import { computed } from "vue";
import accessRaceSheet from "../../../../packages/ackwrap_ui/assets/dashboard/access-race.webp";
import accessRaceRoad from "../../../../packages/ackwrap_ui/assets/dashboard/access-race-road.webp";
import {
  resolveAccessRaceMotion,
  type AccessRaceTone,
} from "../../utils/accessRace";

const props = defineProps<{
  tone: AccessRaceTone;
  latency?: number | null;
}>();

const raceStyle = computed(() => {
  const motion = resolveAccessRaceMotion(props.tone, props.latency);
  if (!motion) return undefined;
  return {
    "--distance": `${(motion.distance * 100).toFixed(2)}%`,
    "--travel-duration": `${motion.travelMs}ms`,
    "--road-duration": `${motion.roadMs}ms`,
  };
});
</script>

<template>
  <span
    class="aw-access-race"
    :data-tone="tone"
    :style="raceStyle"
    aria-hidden="true"
  >
    <span v-if="tone !== 'checking'" class="aw-access-road">
      <span
        class="aw-access-road-strip"
        :style="{ backgroundImage: `url(${accessRaceRoad})` }"
      />
    </span>
    <span v-if="tone !== 'checking'" class="aw-access-runner">
      <span class="aw-access-shadow" />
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
  --road-period: 94px;
  --road-height: 18px;
  --road-duration: 1250ms;
  position: relative;
  display: block;
  inline-size: 100%;
  min-inline-size: 0;
  block-size: 38px;
  overflow: hidden;
  pointer-events: none;
}

.aw-access-race:dir(rtl) {
  --forward: -1;
}

.aw-access-road {
  position: absolute;
  inset-inline: 0;
  inset-block-end: 0;
  block-size: var(--road-height);
  overflow: hidden;
  -webkit-mask-image: linear-gradient(
    90deg,
    transparent,
    #000 14px,
    #000 calc(100% - 14px),
    transparent
  );
  mask-image: linear-gradient(
    90deg,
    transparent,
    #000 14px,
    #000 calc(100% - 14px),
    transparent
  );
}

.aw-access-road-strip {
  position: absolute;
  inset-block-end: 0;
  inset-inline-start: 0;
  inline-size: calc(100% + var(--road-period));
  block-size: var(--road-height);
  background-repeat: repeat-x;
  background-size: var(--road-period) var(--road-height);
  background-position: left bottom;
  will-change: transform;
}

.aw-access-race:dir(rtl) .aw-access-road-strip {
  inset-inline-start: auto;
  inset-inline-end: 0;
  background-position: right bottom;
}

.aw-access-runner {
  /* Percentages use the travel range with room for a full frame at the end. */
  position: absolute;
  inset-block-end: 4px;
  inset-inline: 0 var(--frame-width);
  block-size: var(--frame-height);
  transform: translateX(calc(var(--forward) * var(--distance)));
}

.aw-access-shadow {
  position: absolute;
  inset-inline-start: 8px;
  inset-block-end: 0;
  inline-size: calc(var(--frame-width) * var(--access-art-scale, 1) - 16px);
  block-size: 4px;
  border-radius: 999px;
  background: radial-gradient(
    ellipse at center,
    color-mix(in srgb, var(--text-primary) 18%, transparent) 0%,
    transparent 74%
  );
  transform-origin: center bottom;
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
  --road-duration: 720ms;
}

.aw-access-race[data-tone="mid"] {
  --row: 1;
  --distance: 50%;
  --travel-duration: 680ms;
  --gait-duration: 480ms;
  --road-duration: 1250ms;
}

.aw-access-race[data-tone="mid"] .aw-access-road-strip {
  filter: sepia(0.14) saturate(1.04);
}

.aw-access-race[data-tone="bad"] {
  --row: 2;
  --distance: 25%;
  --travel-duration: 960ms;
  --gait-duration: 760ms;
  --road-duration: 2400ms;
}

.aw-access-race[data-tone="bad"] .aw-access-road-strip {
  filter: sepia(0.3) saturate(0.84) brightness(0.96);
}

.aw-access-race[data-tone="offline"] {
  --row: 3;
  --gait-duration: 1400ms;
}

.aw-access-race[data-tone="offline"] .aw-access-road-strip {
  filter: saturate(0.45);
  opacity: 0.72;
}

@media (prefers-reduced-motion: no-preference) {
  .aw-access-race:not([data-tone="offline"]) .aw-access-runner {
    animation: aw-access-travel var(--travel-duration) ease-out;
  }

  .aw-access-race:not([data-tone="offline"]) .aw-access-road-strip {
    animation: aw-access-road-scroll var(--road-duration) linear infinite;
  }

  .aw-access-race:not([data-tone="offline"]) .aw-access-shadow {
    animation: aw-access-shadow-pulse var(--gait-duration) ease-in-out infinite;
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

@keyframes aw-access-road-scroll {
  from {
    transform: translate3d(0, 0, 0);
  }

  to {
    transform: translate3d(
      calc(var(--forward) * -1 * var(--road-period)),
      0,
      0
    );
  }
}

@keyframes aw-access-shadow-pulse {
  0%,
  100% {
    transform: scaleX(0.95);
    opacity: 0.72;
  }

  50% {
    transform: scaleX(1.06);
    opacity: 0.95;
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
