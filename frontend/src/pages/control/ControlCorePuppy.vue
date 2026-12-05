<script setup lang="ts">
import butterflyStrip from "@/assets/dashboard/fluttering-butterfly.webp";
import restingPuppy from "@/assets/dashboard/resting-puppy.webp";
import puppyStrip from "@/assets/dashboard/running-puppy.webp";
import { onBeforeUnmount, onMounted, ref, watch } from "vue";

const props = defineProps<{ progressLabel: string }>();
const track = ref<HTMLElement | null>(null);
const puppy = ref<HTMLElement | null>(null);
const butterfly = ref<HTMLElement | null>(null);
const progress = ref<HTMLElement | null>(null);

const puppySize = 64;
const inset = 8;
// Keep the progress indicator visible if an operation outlasts the motion cue.
const motionLimit = 5_000;
let width = 0;
let distance = 0;
let period = 1_800;
let phase = 0.25;
let elapsed = 0;
let lastTime: number | undefined;
let frame: number | undefined;
let resize: ResizeObserver | undefined;
let motion: MediaQueryList | undefined;

function pose(at: number) {
  const leftward = at >= 0.5;
  const stride = (1 - Math.cos(Math.PI * ((at * 2) % 1))) / 2;
  return { leftward, stride, along: leftward ? 1 - stride : stride };
}

function paintSprite(
  sprite: HTMLElement,
  x: number,
  y: number,
  leftward: boolean,
  cycle: number,
) {
  sprite.style.transform = `translate(${x}px, ${y}px) scaleX(${leftward ? -1 : 1})`;
  sprite.style.setProperty("--sprite-frame", String(Math.floor(cycle * 4) % 4));
}

function paint(chasing: boolean) {
  if (!track.value || !puppy.value || !butterfly.value || !progress.value)
    return;
  track.value.toggleAttribute("data-chasing", chasing);
  const scale = Math.min(1, width / puppySize);
  const puppyWidth = puppySize * scale;
  const butterflyWidth = 18 * scale;
  const puppyPose = pose(phase);
  const flight = pose((phase + Math.min(0.19, 360 / period)) % 1);
  const puppyX = width / 2 + (puppyPose.along - 0.5) * distance;
  const flightDistance = distance + (puppyWidth - butterflyWidth) / 2;
  const butterflyX = chasing
    ? width / 2 + (flight.along - 0.5) * flightDistance
    : Math.max(
        butterflyWidth / 2,
        Math.min(
          width - butterflyWidth / 2,
          puppyX + (puppyPose.leftward ? -40 : 40) * scale,
        ),
      );
  const clearance =
    Math.abs(butterflyX - puppyX) - (puppyWidth + butterflyWidth) / 2;
  const bob = 5 + 3 * Math.sin(phase * Math.round(period / 760) * 2 * Math.PI);
  const butterflyY = Math.max(0, Math.min(1, clearance / 20)) * bob;

  paintSprite(
    puppy.value,
    puppyX - puppyWidth / 2,
    48 - 36 * scale,
    puppyPose.leftward,
    puppyPose.stride * Math.max(1, Math.round(distance / 40)),
  );
  paintSprite(
    butterfly.value,
    butterflyX - butterflyWidth / 2,
    butterflyY,
    chasing ? flight.leftward : puppyPose.leftward,
    chasing ? phase * Math.round(period / 240) : 0,
  );
  const dash = Math.min(36, width);
  const dashStart = puppyX - (puppyPose.leftward ? 0 : dash);
  progress.value.style.transform = `translateX(${Math.max(0, Math.min(width - dash, dashStart))}px)`;
}

function tick(time: number) {
  const delta = lastTime === undefined ? 0 : time - lastTime;
  elapsed += delta;
  lastTime = time;
  if (elapsed >= motionLimit) {
    frame = undefined;
    paint(false);
    return;
  }
  phase = (phase + delta / period) % 1;
  paint(true);
  frame = requestAnimationFrame(tick);
}

function syncMotion() {
  if (frame !== undefined) cancelAnimationFrame(frame);
  frame = undefined;
  lastTime = undefined;
  const chasing =
    !!props.progressLabel &&
    !!motion?.matches &&
    distance > 0 &&
    elapsed < motionLimit;
  paint(chasing);
  if (chasing && !document.hidden) frame = requestAnimationFrame(tick);
}

watch(
  () => !!props.progressLabel,
  () => {
    elapsed = 0;
    syncMotion();
  },
  { flush: "post" },
);

onMounted(() => {
  const element = track.value;
  if (!element) return;
  motion = window.matchMedia("(prefers-reduced-motion: no-preference)");
  motion.addEventListener("change", syncMotion);
  document.addEventListener("visibilitychange", syncMotion);
  const measure = () => {
    width = element.clientWidth;
    distance = Math.max(0, width - puppySize - 2 * inset);
    period = Math.max(1_800, Math.round((distance * 2_000) / 105));
    syncMotion();
  };
  measure();
  resize = new ResizeObserver(measure);
  resize.observe(element);
});

onBeforeUnmount(() => {
  resize?.disconnect();
  motion?.removeEventListener("change", syncMotion);
  document.removeEventListener("visibilitychange", syncMotion);
  if (frame !== undefined) cancelAnimationFrame(frame);
});
</script>

<template>
  <div
    ref="track"
    class="aw-core-puppy"
    :role="progressLabel ? 'progressbar' : undefined"
    :aria-label="progressLabel || undefined"
    :aria-hidden="!progressLabel ? true : undefined"
  >
    <span v-show="progressLabel" class="chase-progress" aria-hidden="true">
      <span ref="progress"></span>
    </span>
    <span ref="puppy" class="chase-sprite chase-puppy" aria-hidden="true">
      <img :src="restingPuppy" class="resting-puppy" alt="" />
      <img :src="puppyStrip" class="chase-strip" alt="" />
    </span>
    <span
      ref="butterfly"
      class="chase-sprite chase-butterfly"
      aria-hidden="true"
    >
      <img :src="butterflyStrip" class="chase-strip" alt="" />
    </span>
  </div>
</template>

<style scoped>
.aw-core-puppy {
  position: relative;
  block-size: 48px;
  min-inline-size: 0;
  overflow: hidden;
  pointer-events: none;
}

.chase-sprite {
  position: absolute;
  top: 0;
  left: 0;
  overflow: hidden;

  > img {
    block-size: 100%;
    max-width: none;
  }
}

.chase-puppy {
  inline-size: min(100%, 64px);
  aspect-ratio: 64 / 36;
}

.chase-butterfly {
  inline-size: min(28.125%, 18px);
  aspect-ratio: 18 / 12;
}

.chase-strip {
  inline-size: 400%;
  transform: translateX(calc(var(--sprite-frame, 0) * -25%));
}

.chase-puppy > .chase-strip,
[data-chasing] .resting-puppy {
  display: none;
}

[data-chasing] .chase-puppy > .chase-strip {
  display: block;
}

.chase-progress,
.chase-progress > span {
  position: absolute;
  bottom: 0;
  left: 0;
  block-size: 2px;
  border-radius: var(--radius-full);
}

.chase-progress {
  inline-size: 100%;
  background: color-mix(in srgb, var(--color-primary) 16%, transparent);
}

.chase-progress > span {
  inline-size: min(36px, 100%);
  border-block-end: 2px solid var(--color-primary);
}
</style>
