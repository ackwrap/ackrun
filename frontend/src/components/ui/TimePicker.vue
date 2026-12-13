<script setup lang="ts">
import { computed, nextTick, ref } from "vue";
import { Clock3 } from "lucide-vue-next";
import { translate } from "@/services/i18n";
import Button from "./Button.vue";
import PickerPanel from "./PickerPanel.vue";

const value = defineModel<string>();
const props = defineProps<{
  seconds?: boolean;
  disabled?: boolean;
  clearable?: boolean;
}>();
const units = computed(() => [
  { label: translate("小时"), count: 24 },
  { label: translate("分钟"), count: 60 },
  ...(props.seconds ? [{ label: translate("秒"), count: 60 }] : []),
]);
const trigger = ref<HTMLButtonElement>();
const wheels = ref<HTMLElement>();
const open = ref(false);
const draft = ref<number[]>([]);
const digits = (n: number) => String(n).padStart(2, "0");
const display = computed(() =>
  value.value
    ? units.value.map((_, i) => value.value?.split(":")[i] || "00").join(":")
    : units.value.map(() => "--").join(":"),
);

function move(index: number, n: number) {
  const wheel = wheels.value?.children[index] as HTMLElement | undefined;
  if (!wheel) return;
  const next = Math.max(0, Math.min(n, units.value[index].count - 1));
  draft.value[index] = next;
  wheel.scrollTop = next * wheel.children[0].clientHeight;
}

async function show() {
  const parts = value.value?.split(":") ?? [];
  draft.value = units.value.map((_, i) => Number(parts[i]) || 0);
  open.value = true;
  await nextTick();
  draft.value.forEach((n, i) => move(i, n));
}

function scroll(event: Event, index: number) {
  const wheel = event.currentTarget as HTMLElement;
  const n = Math.round(wheel.scrollTop / wheel.children[0].clientHeight);
  draft.value[index] = Math.max(0, Math.min(n, units.value[index].count - 1));
}

function commit(time: string) {
  if (!trigger.value?.matches(":disabled")) value.value = time;
  open.value = false;
}
</script>

<template>
  <button
    ref="trigger"
    type="button"
    class="aw-input aw-time focus-ring mt-1.5 flex w-full items-center justify-between gap-2 tabular-nums disabled:opacity-50"
    :disabled="disabled"
    aria-haspopup="dialog"
    :aria-expanded="open"
    @click="show"
  >
    {{ display }}
    <Clock3 :size="15" class="text-[var(--text-tertiary)]" aria-hidden="true" />
  </button>
  <PickerPanel
    v-if="open && trigger && !disabled"
    :anchor="trigger"
    :title="translate('选择时间')"
    @close="open = false"
  >
    <div class="overflow-y-auto overscroll-contain p-1.5">
      <div
        class="flex pb-1 text-center text-xs text-[var(--text-tertiary)]"
        aria-hidden="true"
      >
        <span v-for="unit in units" :key="unit.label" class="flex-1">{{
          unit.label
        }}</span>
      </div>
      <div ref="wheels" class="wheels relative flex">
        <div
          v-for="(unit, i) in units"
          :key="unit.label"
          role="spinbutton"
          class="wheel focus-ring relative flex-1 cursor-pointer snap-y snap-mandatory overflow-y-auto overscroll-contain rounded-[var(--radius-control)] text-center text-lg tabular-nums select-none"
          tabindex="0"
          :autofocus="i === 0"
          :aria-label="unit.label"
          :aria-valuemin="0"
          :aria-valuemax="unit.count - 1"
          :aria-valuenow="draft[i]"
          @scroll="scroll($event, i)"
          @keydown.up.prevent="move(i, draft[i] + 1)"
          @keydown.down.prevent="move(i, draft[i] - 1)"
          @keydown.home.prevent="move(i, 0)"
          @keydown.end.prevent="move(i, unit.count - 1)"
          @keydown.enter.prevent="commit(draft.map(digits).join(':'))"
        >
          <div
            v-for="n in unit.count"
            :key="n"
            class="snap-center"
            :class="
              draft[i] === n - 1
                ? 'font-semibold text-[var(--color-primary)]'
                : 'text-[var(--text-tertiary)]'
            "
            aria-hidden="true"
            @click="move(i, n - 1)"
          >
            {{ digits(n - 1) }}
          </div>
        </div>
      </div>
      <div
        class="mt-3 flex items-center justify-end gap-2 border-t border-[var(--border-light)] pt-3"
      >
        <Button
          v-if="clearable"
          variant="ghost"
          class="mr-auto"
          size="lg"
          @click="commit('')"
          >{{ translate("清空") }}</Button
        >
        <Button size="lg" @click="open = false">{{ translate("取消") }}</Button>
        <Button
          variant="primary"
          size="lg"
          @click="commit(draft.map(digits).join(':'))"
          >{{ translate("确认") }}</Button
        >
      </div>
    </div>
  </PickerPanel>
</template>

<style scoped>
.aw-time {
  background: var(--bg-input);
  color: var(--text-primary);
}
.wheels {
  --row: 40px;
  --pad: calc(2 * var(--row));
}
.wheels::before {
  content: "";
  position: absolute;
  inset: var(--pad) 0;
  background: var(--color-primary-bg);
  border-radius: var(--radius-control);
}
.wheel {
  height: calc(var(--row) + 2 * var(--pad));
  padding-block: var(--pad);
  line-height: var(--row);
  scrollbar-width: none;
  mask-image: linear-gradient(transparent, black 32%, black 68%, transparent);
}
.wheel::-webkit-scrollbar {
  display: none;
}
@media (max-height: 540px) {
  .wheels {
    --pad: var(--row);
  }
}
</style>
