<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref, watch } from "vue";

const props = defineProps<{ active?: string | number }>();
const thumb = ref<HTMLElement>();
const ink = ref<HTMLElement>();
let resize: ResizeObserver | undefined;
let selection: MutationObserver | undefined;
let motion: Animation | undefined;
let inkMotion: Animation | undefined;
const reduced = window.matchMedia("(prefers-reduced-motion: reduce)");

function cancel() {
  motion?.cancel();
  inkMotion?.cancel();
  thumb.value?.removeAttribute("data-moving");
  motion = undefined;
  inkMotion = undefined;
}

// The dock's accent artwork stays registered with the real buttons. Move it
// opposite the clip so the glass colours only the part it passes over.
function slideDock(
  el: HTMLElement,
  layer: HTMLElement,
  from: DOMRect,
  dx: number,
  dy: number,
) {
  const { offsetLeft: x, offsetTop: y, offsetWidth: w, offsetHeight: h } = el;
  const stretch = Math.min(w * 0.56, Math.abs(dx) * 0.56);
  const frames = [
    // time, travel, extra width, vertical lift
    [0, 0, 0, 0],
    [0.16, 0.38, 0.93, 1],
    [0.32, 0.78, 1, 0.96],
    [0.52, 1.018, 0.45, 0.66],
    [0.73, 1.007, -0.035, -0.08],
    [1, 1, 0, 0],
  ].map(([offset, travel, pull, lift]) => {
    const width = w + (from.width - w) * (1 - travel) + pull * stretch;
    const height = h + (from.height - h) * (1 - travel) + lift * 5;
    const left = x + dx * (1 - travel) + (w - width) / 2;
    const top = y + dy * (1 - travel) + (h - height) / 2;
    return { offset, left, top, width, height };
  });
  el.setAttribute("data-moving", "");
  motion = el.animate(
    frames.map(({ offset, left, top, width, height }) => ({
      offset,
      left: left + "px",
      top: top + "px",
      width: width + "px",
      height: height + "px",
    })),
    350,
  );
  inkMotion = layer.animate(
    frames.map(({ offset, left, top }) => ({
      offset,
      left: -left + "px",
      top: -top + "px",
    })),
    350,
  );
  const running = motion;
  running.onfinish = () => {
    if (motion === running) cancel();
  };
}

function place(animate = false, destination?: HTMLElement) {
  const el = thumb.value;
  const track = el?.parentElement;
  if (!el || !track || !el.offsetParent) return;
  const selected =
    destination ??
    track.querySelector<HTMLElement>(
      ':scope > [aria-expanded="true"].aw-mobile-tab, :scope > [aria-selected="true"], :scope > [aria-current="location"], :scope > label:has(:checked)',
    ) ??
    track.querySelector<HTMLElement>('[data-active="true"]');
  if (!selected) {
    cancel();
    el.style.visibility = "hidden";
    return;
  }
  const from = el.getBoundingClientRect();
  const to = selected.getBoundingClientRect();
  const width = selected.offsetWidth;
  const height = selected.offsetHeight;
  if (!width || !height) return;
  const ready = el.style.visibility === "visible";
  const dx = from.left + from.width / 2 - to.left - to.width / 2;
  const dy = from.top + from.height / 2 - to.top - to.height / 2;
  if (
    !animate &&
    !ink.value &&
    ready &&
    el.offsetLeft === selected.offsetLeft &&
    el.offsetTop === selected.offsetTop &&
    el.offsetWidth === width &&
    el.offsetHeight === height
  )
    return;
  cancel();
  Object.assign(el.style, {
    transform: "",
    left: selected.offsetLeft + "px",
    top: selected.offsetTop + "px",
    width: width + "px",
    height: height + "px",
    visibility: "visible",
  });
  if (ink.value) {
    Object.assign(ink.value.style, {
      transform: "",
      left: -selected.offsetLeft + "px",
      top: -selected.offsetTop + "px",
      width: track.clientWidth + "px",
      height: track.clientHeight + "px",
    });
  }
  if (!ready || !animate || reduced.matches || Math.hypot(dx, dy) < 1) return;
  if (ink.value) return slideDock(el, ink.value, from, dx, dy);
  // Start at the current painted bounds, even if a second tap interrupts us.
  const vertical = Math.abs(dy) > Math.abs(dx);
  const frame = (
    p: number,
    stretch: number,
    offset: number,
    easing: string,
  ) => {
    const sx =
      1 +
      (from.width / width - 1) * (1 - p) +
      (vertical ? -0.06 : 0.55) * stretch;
    const sy =
      1 +
      (from.height / height - 1) * (1 - p) +
      (vertical ? 0.55 : -0.12) * stretch;
    return {
      transform: `translate(${dx * (1 - p)}px,${dy * (1 - p)}px) scale(${sx},${sy})`,
      offset,
      easing,
    };
  };
  motion = el.animate(
    [
      frame(0, 0, 0, "cubic-bezier(.38,0,.74,.55)"),
      frame(0.5, 1, 0.29, "cubic-bezier(.25,.64,.45,1)"),
      frame(1.015, 0, 0.74, "ease-out"),
      frame(1, 0, 1, "linear"),
    ],
    420,
  );
}

// Keep scrollable tab strips native. Only the fixed mobile dock scrubs.
function enableScrubbing(track: HTMLElement, el: HTMLElement) {
  const items = Array.from(
    track.querySelectorAll<HTMLElement>(".aw-mobile-tab"),
  );
  let start: PointerEvent | undefined;
  let target: HTMLElement | undefined;
  let centre = 0;
  let origin = 0;
  let step = 0;

  function down(event: PointerEvent) {
    if (
      !event.isPrimary ||
      event.button !== 0 ||
      !el.offsetParent ||
      event.ctrlKey ||
      event.metaKey ||
      event.shiftKey ||
      event.altKey
    )
      return;
    const first = items[0].getBoundingClientRect();
    const last = items[items.length - 1].getBoundingClientRect();
    origin = first.left + first.width / 2;
    step = (last.left + last.width / 2 - origin) / (items.length - 1);
    if (!step) return;
    start = event;
    const box = track.getBoundingClientRect();
    centre =
      box.left +
      track.clientLeft +
      parseFloat(el.style.left) +
      parseFloat(el.style.width) / 2;
    if (!reduced.matches) track.setAttribute("data-pressing", "");
  }

  function move(event: PointerEvent) {
    if (!start || start.pointerId !== event.pointerId) return;
    if (!target) {
      if (Math.abs(event.clientX - start.clientX) < 6) return;
      track.setPointerCapture(event.pointerId);
      cancel();
    }
    const slot = Math.min(
      items.length - 1,
      Math.max(0, (event.clientX - origin) / step),
    );
    target = items[Math.round(slot)];
    const x = origin + slot * step - centre;
    el.style.transform = `translateX(${x}px)`;
    if (ink.value) ink.value.style.transform = `translateX(${-x}px)`;
  }

  function finish(event?: PointerEvent) {
    if (!start || (event && event.pointerId !== start.pointerId)) return;
    start = undefined;
    track.removeAttribute("data-pressing");
    const drop = target;
    target = undefined;
    if (!drop) return;
    const box = track.getBoundingClientRect();
    const commit =
      event?.type === "pointerup" &&
      event.clientY >= box.top - 24 &&
      event.clientY <= box.bottom + 24;
    if (commit && drop.dataset.active !== "true") drop.click();
    place(true, commit ? drop : undefined);
  }

  function lost(event: PointerEvent) {
    // A touch transfers its implicit capture from the icon to the dock.
    if (event.target === track) finish(event);
  }
  const abort = () => finish();
  const preventDrag = (e: DragEvent) => {
    if (start) e.preventDefault();
  };
  track.addEventListener("pointerdown", down);
  track.addEventListener("pointermove", move);
  window.addEventListener("pointerup", finish);
  track.addEventListener("pointercancel", finish);
  track.addEventListener("lostpointercapture", lost);
  track.addEventListener("dragstart", preventDrag);
  window.addEventListener("blur", abort);
  return () => {
    track.removeEventListener("pointerdown", down);
    track.removeEventListener("pointermove", move);
    window.removeEventListener("pointerup", finish);
    track.removeEventListener("pointercancel", finish);
    track.removeEventListener("lostpointercapture", lost);
    track.removeEventListener("dragstart", preventDrag);
    window.removeEventListener("blur", abort);
    abort();
  };
}

let stopScrubbing: (() => void) | undefined;
watch(ink, () => place(), { flush: "post" });
watch(
  () => props.active,
  () => place(true),
  { flush: "post" },
);
onMounted(() => {
  const track = thumb.value?.parentElement;
  if (!track) return;
  const dock = track.classList.contains("aw-mobile-tabbar");
  if (dock) stopScrubbing = enableScrubbing(track, thumb.value!);
  // Embedded tab lists own their selection and can switch from panel links.
  if (props.active === undefined) {
    selection = new MutationObserver(() => place(true));
    selection.observe(track, {
      subtree: true,
      attributeFilter: ["aria-selected"],
    });
  }
  resize = new ResizeObserver(() => place());
  resize.observe(track);
  for (const item of track.children)
    if (!dock || item !== thumb.value) resize.observe(item);
  reduced.addEventListener("change", cancel);
  place();
});
onBeforeUnmount(() => {
  stopScrubbing?.();
  selection?.disconnect();
  resize?.disconnect();
  reduced.removeEventListener("change", cancel);
  cancel();
});
</script>

<template>
  <span ref="thumb" class="aw-tab-lens" aria-hidden="true">
    <span
      v-if="$slots.ink"
      class="aw-dock-optics absolute inset-0 overflow-hidden"
    >
      <span ref="ink" class="aw-dock-ink grid grid-cols-5 gap-1">
        <slot name="ink" />
      </span>
    </span>
  </span>
</template>
