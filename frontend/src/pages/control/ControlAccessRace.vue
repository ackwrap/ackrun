<script setup lang="ts">
import CreamSticker from "@/components/ui/CreamSticker.vue";
import probeTurtle from "@/assets/dashboard/probe-turtle.svg";

defineProps<{ tone: "checking" | "good" | "mid" | "bad" | "offline" }>();

const stickers = {
  good: "rabbit",
  mid: "squirrel",
  offline: "sleeping-cat",
} as const;
</script>

<template>
  <span class="aw-access-race" :data-tone="tone" aria-hidden="true">
    <span v-if="tone !== 'checking'" class="aw-access-runner">
      <span class="aw-access-gait">
        <img
          v-if="tone === 'bad'"
          :src="probeTurtle"
          class="aw-access-art"
          alt=""
          draggable="false"
        />
        <CreamSticker v-else :kind="stickers[tone]" class="aw-access-art" />
      </span>
    </span>
  </span>
</template>

<style scoped>
.aw-access-race {
  --runner-width: 26px;
  --runner-height: 22px;
  --start-offset: -100%;
  position: relative;
  display: block;
  inline-size: 100%;
  min-inline-size: 0;
  block-size: 26px;
  overflow: hidden;
  pointer-events: none;
}

.aw-access-race:dir(rtl) {
  --start-offset: 100%;
}

.aw-access-race:not([data-tone="checking"], [data-tone="offline"])::before {
  position: absolute;
  inset-inline: 0;
  inset-block-end: 1px;
  block-size: 1px;
  background: var(--border-light);
  content: "";
}

.aw-access-runner {
  /* Its own width is the distance the animal can travel. */
  position: absolute;
  inset-inline: var(--runner-width) 0;
  inset-block-end: 1px;
  block-size: var(--runner-height);
}

.aw-access-race[data-tone="offline"] .aw-access-runner {
  inset-inline: 0 auto;
  inline-size: var(--runner-width);
}

.aw-access-gait {
  position: absolute;
  inset-inline-end: 0;
  inset-block-end: 0;
  display: flex;
  align-items: flex-end;
  justify-content: center;
  inline-size: var(--runner-width);
  block-size: 100%;
}

.aw-access-art {
  display: block;
  inline-size: min(100%, calc(var(--runner-height) * (var(--art-ratio))));
  block-size: auto;
  aspect-ratio: var(--art-ratio);
  object-fit: contain;
}

.aw-access-race[data-tone="good"] {
  --art-ratio: 76 / 75;
  --race-duration: 420ms;
  --strides: 3;
  --lift: -3px;
}

.aw-access-race[data-tone="mid"] {
  --art-ratio: 88 / 84;
  --race-duration: 640ms;
  --strides: 2;
  --lift: -1.5px;
}

.aw-access-race[data-tone="bad"] {
  --art-ratio: 92 / 72;
  --race-duration: 940ms;
  --strides: 2;
  --lift: -0.5px;
}

.aw-access-race[data-tone="offline"] {
  --art-ratio: 192 / 72;
}

.aw-access-race[data-tone="mid"]:dir(ltr) .aw-access-art,
.aw-access-race[data-tone="bad"]:dir(rtl) .aw-access-art {
  transform: scaleX(-1);
}

@media (prefers-reduced-motion: no-preference) {
  .aw-access-race:not([data-tone="offline"]) .aw-access-runner {
    animation: aw-access-travel var(--race-duration) linear;
  }

  .aw-access-race:not([data-tone="offline"]) .aw-access-gait {
    animation: aw-access-step calc(var(--race-duration) / var(--strides))
      ease-in-out var(--strides);
  }
}

@keyframes aw-access-travel {
  from {
    transform: translateX(var(--start-offset));
  }
  to {
    transform: translateX(0);
  }
}

@keyframes aw-access-step {
  0%,
  100% {
    transform: translateY(0);
  }
  50% {
    transform: translateY(var(--lift));
  }
}
</style>
