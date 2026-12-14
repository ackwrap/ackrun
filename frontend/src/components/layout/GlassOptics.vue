<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from "vue";

interface LensFilter {
  id: string;
  source: string;
}

// Red and green encode the horizontal and vertical sampling offsets of a
// rounded lens. Only its curved rim refracts, leaving the centre undistorted.
function lens(width: number, height: number, rawRadius: number) {
  const radius = Math.max(0, Math.min(rawRadius || 0, width / 2, height / 2));
  const canvas = document.createElement("canvas");
  canvas.width = width;
  canvas.height = height;
  const ctx = canvas.getContext("2d");
  if (!ctx) return "";
  const pixels = ctx.createImageData(width, height);
  for (let y = 0; y < height; y++) {
    const dy = y - Math.max(radius, Math.min(y, height - radius));
    for (let x = 0; x < width; x++) {
      const dx = x - Math.max(radius, Math.min(x, width - radius));
      // Only the rounded corners need a two-axis distance calculation.
      const length = dx && dy ? Math.hypot(dx, dy) : Math.abs(dx || dy);
      const depth = Math.max(0, radius - length);
      const bend = length && depth < 10 ? (1 - depth / 10) ** 2 / length : 0;
      const i = 4 * (y * width + x);
      pixels.data[i] = 128 - 118 * dx * bend;
      pixels.data[i + 1] = 128 - 118 * dy * bend;
      pixels.data[i + 2] = 128;
      pixels.data[i + 3] = 255;
    }
  }
  ctx.putImageData(pixels, 0, 0);
  return canvas.toDataURL();
}

// SVG feDisplacementMap inside backdrop-filter only composites reliably on
// Chromium; Safari/WebKit and Firefox silently drop the entire backdrop-filter.
function supportsBackdropLens() {
  return (
    typeof CSS !== "undefined" &&
    CSS.supports("backdrop-filter", "blur(1px)") &&
    /\bChrom(?:e|ium)\//.test(navigator.userAgent)
  );
}

const cardId = "aw-card-lens";
const dockId = "aw-dock-lens";
const host = ref<SVGSVGElement>();
const filters = ref<(LensFilter | undefined)[]>([]);
const activeFilters = computed(() =>
  filters.value.filter((entry): entry is LensFilter => Boolean(entry)),
);
const cleanup: (() => void)[] = [];

onMounted(() => {
  const root = host.value?.parentElement;
  if (!root) return;

  const canLens = supportsBackdropLens();
  const reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)");
  const reducedTransparency = window.matchMedia(
    "(prefers-reduced-transparency: reduce)",
  );
  const increasedContrast = window.matchMedia("(prefers-contrast: more)");
  const forcedColors = window.matchMedia("(forced-colors: active)");
  const queries = [
    reducedMotion,
    reducedTransparency,
    increasedContrast,
    forcedColors,
  ];
  const isOpticsDisabled = () => queries.some((query) => query.matches);

  const elements = Array.from(
    root.querySelectorAll<HTMLElement>(
      ".aw-topbar, .aw-sidebar, .aw-mobile-tabbar",
    ),
  );
  const updaters: ((immediate?: boolean) => void)[] = [];

  // Only the card displacement map needs to pause while the entire page
  // moves. Keep the blur, highlights and navigation lenses in place.
  const scroll = root.querySelector<HTMLElement>(".aw-page-scroll");
  const sidebar = root.querySelector<HTMLElement>(".aw-sidebar");
  if (canLens && scroll) {
    let idle: number | undefined;
    let resizing = false;
    const sync = () => {
      scroll.toggleAttribute(
        "data-glass-moving",
        resizing || idle !== undefined,
      );
    };
    const onScroll = () => {
      if (isOpticsDisabled()) return;
      if (idle !== undefined) window.clearTimeout(idle);
      idle = window.setTimeout(() => {
        idle = undefined;
        sync();
      }, 120);
      sync();
    };
    const onWidth = (event: TransitionEvent) => {
      if (event.target !== sidebar || event.propertyName !== "width") return;
      resizing = event.type === "transitionrun";
      sync();
    };
    scroll.addEventListener("scroll", onScroll, { passive: true });
    const events = [
      "transitionrun",
      "transitionend",
      "transitioncancel",
    ] as const;
    for (const type of events) sidebar?.addEventListener(type, onWidth);
    cleanup.push(() => {
      window.clearTimeout(idle);
      scroll.removeEventListener("scroll", onScroll);
      for (const type of events) sidebar?.removeEventListener(type, onWidth);
      scroll.removeAttribute("data-glass-moving");
    });
  }

  elements.forEach((element, i) => {
    const id = "aw-lens-" + i;
    let lastKey = "";
    let debounceTimer: number | undefined;
    let initialized = false;

    const clearLens = () => {
      if (debounceTimer !== undefined) {
        window.clearTimeout(debounceTimer);
        debounceTimer = undefined;
      }
      lastKey = "";
      filters.value[i] = undefined;
      element.style.removeProperty("--lens");
    };

    const computeLens = () => {
      debounceTimer = undefined;
      if (!canLens || isOpticsDisabled()) {
        clearLens();
        return;
      }
      const width = element.offsetWidth;
      const height = element.offsetHeight;
      if (!width || !height || width * height > 1000000) {
        clearLens();
        return;
      }
      const rawRadius = parseFloat(
        getComputedStyle(element).borderTopLeftRadius,
      );
      const radius = Math.max(
        0,
        Math.min(rawRadius || 0, width / 2, height / 2),
      );
      const key = `${width}x${height}x${radius.toFixed(1)}`;
      if (key === lastKey) return;
      const source = lens(width, height, radius);
      if (!source) return;
      lastKey = key;
      filters.value[i] = { id, source };
      element.style.setProperty("--lens", `url(#${id})`);
    };

    const scheduleLens = (immediate = false) => {
      if (!canLens || isOpticsDisabled()) {
        clearLens();
        return;
      }
      if (debounceTimer !== undefined) {
        window.clearTimeout(debounceTimer);
        debounceTimer = undefined;
      }
      if (immediate || !initialized) {
        initialized = true;
        computeLens();
        return;
      }
      debounceTimer = window.setTimeout(computeLens, 90);
    };

    const observer = new ResizeObserver(() => scheduleLens(false));
    if (canLens) observer.observe(element);

    const onTransitionEnd = (event: TransitionEvent) => {
      if (
        event.target === element &&
        (event.propertyName === "width" ||
          event.propertyName === "height" ||
          event.propertyName === "border-radius")
      ) {
        scheduleLens(true);
      }
    };
    if (canLens) element.addEventListener("transitionend", onTransitionEnd);

    let frame: number | undefined;
    let clientX = 0;
    let clientY = 0;
    function paintLight() {
      frame = undefined;
      const box = element.getBoundingClientRect();
      element.style.setProperty(
        "--light",
        `${clientX - box.left}px ${clientY - box.top}px`,
      );
    }
    function light(e: PointerEvent) {
      if (isOpticsDisabled() || e.pointerType !== "mouse") return;
      clientX = e.clientX;
      clientY = e.clientY;
      frame ??= window.requestAnimationFrame(paintLight);
    }
    const clearLight = () => {
      if (frame !== undefined) window.cancelAnimationFrame(frame);
      frame = undefined;
      element.style.removeProperty("--light");
    };
    element.addEventListener("pointermove", light, { passive: true });
    element.addEventListener("pointerleave", clearLight);
    element.addEventListener("pointercancel", clearLight);
    updaters.push((immediate) => {
      if (isOpticsDisabled()) clearLight();
      scheduleLens(immediate);
    });

    cleanup.push(() => {
      observer.disconnect();
      if (canLens)
        element.removeEventListener("transitionend", onTransitionEnd);
      element.removeEventListener("pointermove", light);
      element.removeEventListener("pointerleave", clearLight);
      element.removeEventListener("pointercancel", clearLight);
      clearLens();
      clearLight();
    });
  });

  // Share a single normalized map across cards, including lazily mounted pages.
  const cardIndex = elements.length;
  const clearCards = () => {
    root.style.removeProperty("--card-lens");
    root.style.removeProperty("--dock-lens");
    filters.value[cardIndex] = undefined;
    filters.value[cardIndex + 1] = undefined;
  };
  cleanup.push(clearCards);

  const syncPreferences = () => {
    if (canLens && !isOpticsDisabled()) {
      const source = lens(360, 240, 20);
      if (source) {
        filters.value[cardIndex] = { id: cardId, source };
        root.style.setProperty("--card-lens", "url(#aw-card-lens)");
      }
      const dock = lens(96, 54, 27);
      if (dock) {
        filters.value[cardIndex + 1] = { id: dockId, source: dock };
        root.style.setProperty("--dock-lens", "url(#aw-dock-lens)");
      }
    } else {
      clearCards();
    }
    updaters.forEach((update) => update(true));
  };
  syncPreferences();
  queries.forEach((query) => query.addEventListener("change", syncPreferences));
  cleanup.push(() => {
    queries.forEach((query) =>
      query.removeEventListener("change", syncPreferences),
    );
  });
});

onBeforeUnmount(() => cleanup.forEach((release) => release()));
</script>

<template>
  <svg
    ref="host"
    width="0"
    height="0"
    aria-hidden="true"
    class="pointer-events-none absolute"
  >
    <defs>
      <filter
        v-for="entry in activeFilters"
        :key="entry.id"
        :id="entry.id"
        x="0"
        y="0"
        width="100%"
        height="100%"
        color-interpolation-filters="sRGB"
      >
        <feImage
          :href="entry.source"
          width="100%"
          height="100%"
          preserveAspectRatio="none"
          result="lens"
        />
        <feDisplacementMap
          in="SourceGraphic"
          in2="lens"
          :scale="entry.id === dockId ? 9 : entry.id === cardId ? 19 : 46"
          xChannelSelector="R"
          yChannelSelector="G"
        />
      </filter>
    </defs>
  </svg>
</template>
