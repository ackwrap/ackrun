import { onBeforeUnmount, onMounted, ref } from "vue";

export const narrowViewportQuery = "(max-width: 639px)";

export function useNarrowViewport(query = narrowViewportQuery) {
  const media =
    typeof window !== "undefined" && typeof window.matchMedia === "function"
      ? window.matchMedia(query)
      : null;
  const isNarrowViewport = ref(Boolean(media?.matches));

  function sync(event?: MediaQueryListEvent) {
    isNarrowViewport.value = event ? event.matches : Boolean(media?.matches);
  }

  onMounted(() => {
    if (!media) return;
    sync();
    media.addEventListener("change", sync);
  });

  onBeforeUnmount(() => {
    media?.removeEventListener("change", sync);
  });

  return isNarrowViewport;
}
