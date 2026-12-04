<script setup lang="ts">
import { useId } from "vue";
import accessRaceSheet from "../../../../packages/ackwrap_ui/assets/dashboard/access-race.webp";

defineProps<{ tone: "checking" | "good" | "mid" | "bad" | "offline" }>();

const patternId = useId();
</script>

<template>
  <span class="aw-access-race" :data-tone="tone" aria-hidden="true">
    <span v-if="tone !== 'checking'" class="aw-access-road">
      <svg class="aw-access-road-strip" preserveAspectRatio="none">
        <defs>
          <pattern
            :id="patternId"
            width="120"
            height="14"
            patternUnits="userSpaceOnUse"
          >
            <path
              class="aw-meadow-wash"
              d="M0,11.2 Q30,10.3 60,11.2 T120,11.2 L120,14 L0,14 Z"
            />
            <path
              class="aw-meadow-soil"
              d="M0,11.2 Q30,10.3 60,11.2 T120,11.2"
              fill="none"
            />
            <path
              class="aw-meadow-soil-trace"
              d="M22,12.7 Q28,12.4 34,12.7 M80,12.6 Q85,12.9 91,12.6"
              fill="none"
            />
            <g class="aw-meadow-grass" fill="none">
              <path
                d="M14,11 Q12.2,7.8 10.6,6.4 M14.2,11 Q14.5,6.8 15.3,4.8 M14.5,11 Q16.6,8.0 18.2,6.8"
              />
              <path d="M46,10.9 Q47,8.2 48.4,7.2" />
              <path
                d="M68,11.1 Q66.2,8.2 64.8,7.0 M68.3,11.1 Q70.2,8.0 71.8,6.6"
              />
              <path
                d="M97.5,11 Q96.4,8.2 95.2,6.9 M98,11 Q99.8,7.6 101.4,6.0"
              />
            </g>
            <g class="aw-meadow-pebbles">
              <ellipse cx="37" cy="12.1" rx="1.8" ry="0.95" />
              <ellipse cx="40.5" cy="12.4" rx="1.2" ry="0.7" />
              <ellipse cx="111" cy="12.2" rx="1.4" ry="0.8" />
            </g>
            <g v-if="tone === 'good' || tone === 'mid'" class="aw-meadow-bloom">
              <path
                class="aw-meadow-stem"
                d="M68.2,11 Q68.4,7.2 68.8,5.4"
                fill="none"
              />
              <circle class="aw-meadow-flower" cx="68.9" cy="4.8" r="1.35" />
            </g>
          </pattern>
        </defs>
        <rect width="100%" height="14" :fill="`url(#${patternId})`" />
      </svg>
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
  --road-period: 120px;
  --road-duration: 1350ms;
  --meadow-soil: color-mix(
    in srgb,
    var(--border-default) 70%,
    var(--text-tertiary)
  );
  --meadow-wash: color-mix(in srgb, var(--bg-inset) 55%, transparent);
  --meadow-grass: color-mix(in srgb, var(--text-tertiary) 60%, transparent);
  --meadow-pebble: color-mix(in srgb, var(--text-tertiary) 45%, transparent);
  --meadow-flower: var(--color-warning);
  position: relative;
  display: block;
  inline-size: 100%;
  min-inline-size: 0;
  block-size: 36px;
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
  block-size: 14px;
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
  display: block;
  position: absolute;
  inset-block-end: 0;
  inset-inline-start: 0;
  inline-size: calc(100% + var(--road-period));
  block-size: 14px;
  will-change: transform;
}

.aw-access-race:dir(rtl) .aw-access-road-strip {
  inset-inline-start: auto;
  inset-inline-end: 0;
}

.aw-meadow-wash {
  fill: var(--meadow-wash);
}

.aw-meadow-soil {
  stroke: var(--meadow-soil);
  stroke-width: 1.25;
  stroke-linecap: round;
}

.aw-meadow-soil-trace {
  stroke: var(--meadow-soil);
  stroke-width: 0.9;
  stroke-linecap: round;
  opacity: 0.45;
}

.aw-meadow-grass {
  stroke: var(--meadow-grass);
  stroke-width: 1.15;
  stroke-linecap: round;
}

.aw-meadow-pebbles {
  fill: var(--meadow-pebble);
}

.aw-meadow-stem {
  stroke: var(--meadow-grass);
  stroke-width: 1;
  stroke-linecap: round;
}

.aw-meadow-flower {
  fill: var(--meadow-flower);
}

.aw-access-runner {
  /* Percentages use the travel range with room for a full frame at the end. */
  position: absolute;
  inset-block-end: 2px;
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
    color-mix(in srgb, var(--text-primary) 16%, transparent) 0%,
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
  --road-duration: 780ms;
  --meadow-soil: color-mix(
    in srgb,
    var(--color-success) 50%,
    var(--text-tertiary)
  );
  --meadow-wash: color-mix(in srgb, var(--color-success) 12%, transparent);
  --meadow-grass: color-mix(
    in srgb,
    var(--color-success) 72%,
    var(--text-secondary)
  );
  --meadow-pebble: color-mix(
    in srgb,
    var(--color-success) 38%,
    var(--text-tertiary)
  );
  --meadow-flower: #f2be42;
}

.aw-access-race[data-tone="mid"] {
  --row: 1;
  --distance: 50%;
  --travel-duration: 680ms;
  --gait-duration: 480ms;
  --road-duration: 1350ms;
  --meadow-soil: color-mix(
    in srgb,
    var(--color-warning) 52%,
    var(--text-tertiary)
  );
  --meadow-wash: color-mix(in srgb, var(--color-warning) 11%, transparent);
  --meadow-grass: color-mix(
    in srgb,
    var(--color-warning) 78%,
    var(--text-secondary)
  );
  --meadow-pebble: color-mix(
    in srgb,
    var(--color-warning) 42%,
    var(--text-tertiary)
  );
  --meadow-flower: color-mix(in srgb, var(--color-warning) 85%, #fff5d6);
}

.aw-access-race[data-tone="bad"] {
  --row: 2;
  --distance: 25%;
  --travel-duration: 960ms;
  --gait-duration: 760ms;
  --road-duration: 2600ms;
  --meadow-soil: color-mix(
    in srgb,
    var(--color-error) 46%,
    var(--text-tertiary)
  );
  --meadow-wash: color-mix(in srgb, var(--color-error) 10%, transparent);
  --meadow-grass: color-mix(
    in srgb,
    var(--color-error) 62%,
    var(--text-tertiary)
  );
  --meadow-pebble: color-mix(
    in srgb,
    var(--color-error) 44%,
    var(--text-tertiary)
  );
}

.aw-access-race[data-tone="offline"] {
  --row: 3;
  --gait-duration: 1400ms;
  --meadow-soil: color-mix(
    in srgb,
    var(--border-default) 85%,
    var(--text-tertiary)
  );
  --meadow-wash: color-mix(in srgb, var(--bg-inset) 50%, transparent);
  --meadow-grass: color-mix(in srgb, var(--text-tertiary) 55%, transparent);
  --meadow-pebble: color-mix(in srgb, var(--text-tertiary) 45%, transparent);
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
