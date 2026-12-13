import { webviewScale } from "@/utils/webviewScale";
import {
  computed,
  onBeforeUnmount,
  onMounted,
  ref,
  watch,
  type Ref,
} from "vue";

export function useAdaptiveActions(
  headerRow: Ref<HTMLElement | null>,
  statusGroup: Ref<HTMLElement | null>,
  actionsRow: Ref<HTMLElement | null>,
  actionsId: string,
  alwaysOverflow = false,
) {
  const constrained = ref(true);
  const actionsCollapsed = computed(() => alwaysOverflow || constrained.value);
  const actionsOpen = ref(false);
  watch(actionsCollapsed, () => closeActions());
  let resizeObserver: ResizeObserver | undefined;
  let mutationObserver: MutationObserver | undefined;
  let frame = 0;
  let mounted = false;
  let actionsWidth = 0;
  let focused: HTMLElement | null = null;

  function contentWidth(element: HTMLElement) {
    const children = Array.from(element.children).filter(
      (child) => getComputedStyle(child).display !== "none",
    );
    const gap = parseFloat(getComputedStyle(element).columnGap) || 0;
    return (
      children.reduce(
        (width, child) => width + child.getBoundingClientRect().width,
        0,
      ) /
        webviewScale() +
      Math.max(0, children.length - 1) * gap
    );
  }

  function measure() {
    if (!headerRow.value || !statusGroup.value || !actionsRow.value) return;
    // Dropdown buttons stretch to one width; measure their natural widths only
    // while they are laid out horizontally, including the hidden measuring row.
    if (getComputedStyle(actionsRow.value).flexDirection !== "column") {
      actionsWidth = contentWidth(actionsRow.value);
    }
    const gap = parseFloat(getComputedStyle(headerRow.value).columnGap) || 0;
    constrained.value =
      contentWidth(statusGroup.value) + actionsWidth + gap >
      headerRow.value.clientWidth;
  }

  function scheduleMeasure() {
    if (!mounted) return;
    cancelAnimationFrame(frame);
    frame = requestAnimationFrame(measure);
  }

  function observeChildren() {
    for (const row of [statusGroup.value, actionsRow.value]) {
      if (!row) continue;
      for (const child of row.children) resizeObserver?.observe(child);
    }
    scheduleMeasure();
  }

  function closeActions(focusTrigger = false) {
    actionsOpen.value = false;
    if (focusTrigger) {
      headerRow.value
        ?.querySelector<HTMLButtonElement>(`[aria-controls='${actionsId}']`)
        ?.focus();
    }
  }

  function outside(event: Event) {
    if (alwaysOverflow && event.type === "focusin") {
      focused =
        event.target instanceof HTMLElement &&
        headerRow.value?.contains(event.target)
          ? event.target
          : null;
    }
    if (!actionsOpen.value || !(event.target instanceof Node)) return;
    const inside = alwaysOverflow
      ? actionsRow.value?.contains(event.target) ||
        headerRow.value
          ?.querySelector(`[aria-controls='${actionsId}']`)
          ?.contains(event.target)
      : headerRow.value?.contains(event.target);
    if (!inside) closeActions();
  }

  function blur(event: FocusEvent) {
    if (
      alwaysOverflow &&
      focused &&
      event.target === focused &&
      focused.getClientRects().length > 0
    ) {
      focused = null;
    }
  }

  function escape(event: KeyboardEvent) {
    if (event.key === "Escape" && actionsOpen.value) {
      event.preventDefault();
      closeActions(true);
    }
  }

  function chooseAction(event: MouseEvent) {
    if (
      actionsCollapsed.value &&
      event.target instanceof Element &&
      event.target.closest("button")
    ) {
      closeActions(true);
    }
  }

  onMounted(() => {
    mounted = true;
    document.addEventListener("pointerdown", outside);
    document.addEventListener("focusin", outside);
    document.addEventListener("focusout", blur);
    document.addEventListener("keydown", escape);
    if (alwaysOverflow) {
      // Inline commands move in and out of the persistent overflow menu at
      // the container breakpoint. Do not leave focus on a hidden command.
      resizeObserver = new ResizeObserver(() => {
        if (focused?.isConnected && !focused.getClientRects().length) {
          focused = null;
          closeActions(true);
        }
      });
      if (headerRow.value) resizeObserver.observe(headerRow.value);
      return;
    }
    resizeObserver = new ResizeObserver(scheduleMeasure);
    for (const element of [
      headerRow.value,
      statusGroup.value,
      actionsRow.value,
    ]) {
      if (element) resizeObserver.observe(element);
    }
    mutationObserver = new MutationObserver(observeChildren);
    if (headerRow.value) {
      mutationObserver.observe(headerRow.value, {
        childList: true,
        characterData: true,
        subtree: true,
      });
    }
    observeChildren();
    void document.fonts.ready.then(scheduleMeasure);
  });

  onBeforeUnmount(() => {
    mounted = false;
    resizeObserver?.disconnect();
    mutationObserver?.disconnect();
    cancelAnimationFrame(frame);
    document.removeEventListener("pointerdown", outside);
    document.removeEventListener("focusin", outside);
    document.removeEventListener("focusout", blur);
    document.removeEventListener("keydown", escape);
  });

  return { actionsCollapsed, actionsOpen, chooseAction };
}
