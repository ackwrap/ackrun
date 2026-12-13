<script setup lang="ts">
import {
  computed,
  nextTick,
  onBeforeUnmount,
  onMounted,
  ref,
  shallowRef,
} from "vue";
import { Check, Search } from "lucide-vue-next";
import { translate } from "@/services/i18n";
import PickerPanel from "./PickerPanel.vue";

// Keep the actual form control as the source of truth, including Vue's
// non-string option values and change handlers that roll back failed saves.
const list = ref<HTMLElement>();
const field = shallowRef<HTMLSelectElement>();
const title = ref("");
const query = ref("");
const active = ref(-1);
const options = computed(() =>
  Array.from(field.value?.options ?? [], (option, index) => ({
    option,
    index,
    label: option.label || translate("留空"),
    group: option.closest("optgroup")?.label,
    disabled: option.matches(":disabled"),
    selected: option.selected,
  })).filter(({ option }) => !option.closest("[hidden]")),
);
const filtered = computed(() => {
  const term = query.value.trim().toLowerCase();
  return term
    ? options.value.filter(({ label, group }) =>
        `${group ?? ""} ${label}`.toLowerCase().includes(term),
      )
    : options.value;
});
const enabled = computed(() => filtered.value.filter((row) => !row.disabled));

function fieldTitle(select: HTMLSelectElement) {
  const ariaLabel = select.getAttribute("aria-label")?.trim();
  if (ariaLabel) return ariaLabel;
  const label = select.labels?.[0];
  let caption = "";
  if (label) {
    const beforeNodes: ChildNode[] = [];
    for (const node of label.childNodes) {
      if (node === select || node.contains(select)) break;
      beforeNodes.push(node);
    }
    const directText = beforeNodes
      .filter((node) => node.nodeType === Node.TEXT_NODE)
      .map((node) => node.textContent?.trim() ?? "")
      .filter(Boolean)
      .join(" ");
    const firstSpanText = beforeNodes
      .find(
        (node): node is HTMLSpanElement =>
          node instanceof HTMLSpanElement && Boolean(node.textContent?.trim()),
      )
      ?.textContent?.trim();
    caption = directText || firstSpanText || "";
  }
  return caption || select.title.trim() || translate("请选择");
}

function highlight(index = -1) {
  active.value = index;
  void nextTick(() => {
    list.value
      ?.querySelector(`[data-index="${index}"]`)
      ?.scrollIntoView({ block: "nearest" });
  });
}

// A refresh can replace the options while the picker is open.
const changes = new MutationObserver(close);
function close() {
  changes.disconnect();
  field.value = undefined;
}

async function open(select: HTMLSelectElement) {
  select.focus({ preventScroll: true });
  query.value = "";
  field.value = select;
  title.value = fieldTitle(select);
  changes.observe(select, {
    childList: true,
    subtree: true,
    characterData: true,
    attributes: true,
    attributeFilter: ["disabled", "hidden", "label", "value"],
  });
  await nextTick();
  if (select !== field.value) return;
  list.value?.focus({ preventScroll: true });
  highlight(
    enabled.value.find((row) => row.selected)?.index ?? enabled.value[0]?.index,
  );
}

function choose(index: number) {
  const select = field.value;
  const row = enabled.value.find((row) => row.index === index);
  if (!select || !row) return;
  close();
  if (
    !select.isConnected ||
    select.matches(":disabled") ||
    select.options[index] !== row.option ||
    row.option.matches(":disabled") ||
    select.selectedIndex === index
  )
    return;
  select.selectedIndex = index;
  select.dispatchEvent(new Event("input", { bubbles: true }));
  select.dispatchEvent(new Event("change", { bubbles: true }));
}

function target(event: Event) {
  const el = event.target;
  return el instanceof HTMLSelectElement &&
    !el.multiple &&
    el.size <= 1 &&
    !el.matches(":disabled") &&
    !event.defaultPrevented
    ? el
    : null;
}

// Chromium opens its OS picker on mousedown. Wait for click to open ours
// so dragging to scroll on a phone never activates the field.
function press(event: MouseEvent) {
  if (event.button === 0 && target(event)) event.preventDefault();
}
function click(event: MouseEvent) {
  const select = target(event);
  if (!select || event.button !== 0) return;
  event.preventDefault();
  void open(select);
}

function keydown(event: KeyboardEvent) {
  if (event.isComposing) return;
  const { key } = event;
  if (!field.value) {
    const select = target(event);
    if (!select || !["Enter", " ", "ArrowDown", "ArrowUp", "F4"].includes(key))
      return;
    event.preventDefault();
    void open(select);
    return;
  }
  if (
    event.target !== list.value &&
    !(event.target instanceof HTMLInputElement)
  )
    return;
  const rows = enabled.value;
  const current = rows.findIndex((row) => row.index === active.value);
  if (key === "Enter" || (key === " " && event.target === list.value)) {
    event.preventDefault();
    choose(active.value);
    return;
  }
  if (key === "ArrowDown" || key === "ArrowUp") {
    event.preventDefault();
    if (!rows.length) return;
    highlight(
      rows[
        (current + (key === "ArrowDown" ? 1 : -1) + rows.length) % rows.length
      ]?.index,
    );
  } else if (event.target === list.value && (key === "Home" || key === "End")) {
    event.preventDefault();
    highlight(rows[key === "Home" ? 0 : rows.length - 1]?.index);
  }
}

onMounted(() => {
  document.addEventListener("mousedown", press, true);
  document.addEventListener("click", click, true);
  window.addEventListener("keydown", keydown, true);
});
onBeforeUnmount(() => {
  close();
  document.removeEventListener("mousedown", press, true);
  document.removeEventListener("click", click, true);
  window.removeEventListener("keydown", keydown, true);
});
</script>

<template>
  <PickerPanel v-if="field" :anchor="field" :title="title" @close="close">
    <div v-if="options.length > 10" class="relative mx-1 my-2 shrink-0">
      <Search
        class="pointer-events-none absolute top-1/2 left-3 -translate-y-1/2 text-[var(--text-tertiary)]"
        :size="16"
      />
      <input
        type="search"
        class="w-full !pl-9"
        :placeholder="translate('搜索选项')"
        :aria-label="translate('搜索选项')"
        :value="query"
        @input="
          query = ($event.target as HTMLInputElement).value;
          highlight(enabled[0]?.index);
        "
      />
    </div>
    <div
      ref="list"
      role="listbox"
      tabindex="0"
      autofocus
      :aria-label="title"
      :aria-activedescendant="active >= 0 ? `aw-option-${active}` : undefined"
      class="picker-list"
    >
      <template v-for="(row, i) in filtered" :key="row.index">
        <div
          v-if="row.group && filtered[i - 1]?.group !== row.group"
          class="px-3 pt-3 pb-1 text-xs font-semibold break-words text-[var(--text-tertiary)]"
        >
          {{ row.group }}
        </div>
        <div
          :id="`aw-option-${row.index}`"
          :data-index="row.index"
          role="option"
          :aria-label="row.label"
          :aria-selected="row.selected"
          :aria-disabled="row.disabled"
          :class="{ highlighted: active === row.index }"
          @click="choose(row.index)"
        >
          <span class="min-w-0 flex-1 [overflow-wrap:anywhere]">{{
            row.label
          }}</span>
          <Check
            v-if="row.selected"
            class="shrink-0"
            :size="18"
            :stroke-width="2.5"
          />
        </div>
      </template>
      <p
        v-if="!filtered.length"
        role="status"
        class="px-3 py-5 text-center text-[var(--text-tertiary)]"
      >
        {{ translate("没有可选项") }}
      </p>
    </div>
  </PickerPanel>
</template>

<style scoped>
.picker-list {
  overflow-y: auto;
  overscroll-behavior: contain;
  outline: none;
}
[role="option"] {
  display: flex;
  align-items: center;
  gap: 12px;
  min-height: 48px;
  padding: 7px 14px;
  border-radius: var(--radius-control);
  cursor: pointer;
}
@media (hover: hover) {
  [role="option"]:hover:not([aria-disabled="true"]) {
    background: var(--bg-hover);
  }
}
[role="option"][aria-selected="true"] {
  color: var(--color-primary);
  background: var(--color-primary-bg);
  font-weight: 600;
}
[role="option"][aria-disabled="true"] {
  cursor: not-allowed;
  color: var(--text-tertiary);
  opacity: 0.65;
}
.picker-list:focus-visible .highlighted,
div:has(> input:focus) + .picker-list .highlighted {
  box-shadow: inset 0 0 0 1px var(--color-primary);
}
</style>
