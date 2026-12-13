import { onBeforeUnmount, onMounted, ref } from "vue";
import { hasNativeMobileShell } from "@/services/mobileBridge";

export function useNarrowViewport(query = "(max-width: 639px)") {
  const media =
    hasNativeMobileShell() && typeof window.matchMedia === "function"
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
