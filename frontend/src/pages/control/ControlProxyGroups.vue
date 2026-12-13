<script setup lang="ts">
import { vSpotlight } from "@/directives/spotlight";
import { translate } from "@/services/i18n";
import { computed, nextTick, ref } from "vue";
import { ChevronRight, Layers, Maximize2, Search, X } from "lucide-vue-next";
import CreamSticker from "@/components/ui/CreamSticker.vue";
import type { ProxyMap } from "@/services/clash";
import {
  activityInitial,
  isProxyGroup,
  latencyTier,
  latestProxyDelay,
  resolveProxyName,
  type LatencyTier,
} from "@/utils/controlActivity";
import { proxyGroupFlagStyle, proxyGroupRegion } from "@/utils/proxyGroupFlags";
import ControlProxyWorkbenchModal from "./ControlProxyWorkbenchModal.vue";

const props = defineProps<{
  isRunning: boolean;
  proxies: ProxyMap | null;
  proxyRates: Record<string, number>;
  error: string;
}>();
const emit = defineEmits<{
  refresh: [];
  notify: [message: string, type: "success" | "error" | "info"];
}>();
const groups = computed(() =>
  Object.values(props.proxies || {})
    .filter(isProxyGroup)
    .map((group) => ({ ...group, region: proxyGroupRegion(group.name) })),
);
const groupSearch = ref("");
const groupSearchOpen = ref(false);
const groupSearchInput = ref<HTMLInputElement | null>(null);
const groupSearchToggle = ref<HTMLButtonElement | null>(null);
const filteredGroups = computed(() => {
  const keyword = groupSearch.value.trim().toLowerCase();
  return groups.value.filter((group) =>
    group.name.toLowerCase().includes(keyword),
  );
});
const workbenchOpen = ref(false);
const workbenchInitialGroup = ref("");

const currentNode = (name: string) =>
  resolveProxyName(name, props.proxies || {});
const groupDelay = (name: string) =>
  props.proxies ? latestProxyDelay(name, props.proxies) : null;

function delayPillClass(tier: LatencyTier): string {
  switch (tier) {
    case "good":
      return "bg-[var(--latency-good-bg)] text-[var(--latency-good-text)]";
    case "mid":
      return "bg-[var(--latency-mid-bg)] text-[var(--latency-mid-text)]";
    case "bad":
      return "bg-[var(--latency-bad-bg)] text-[var(--latency-bad-text)]";
    default:
      return "bg-[var(--bg-surface)] text-[var(--text-tertiary)]";
  }
}

function closeGroupSearch() {
  groupSearchOpen.value = false;
  groupSearch.value = "";
  groupSearchToggle.value?.focus();
}
async function toggleGroupSearch() {
  if (groupSearchOpen.value) {
    closeGroupSearch();
    return;
  }
  groupSearchOpen.value = true;
  await nextTick();
  groupSearchInput.value?.focus();
}
function openWorkbench(initialGroup = "") {
  workbenchInitialGroup.value = initialGroup;
  workbenchOpen.value = true;
}
</script>

<template>
  <section
    v-spotlight
    class="aw-card aw-cream-card flex h-[320px] min-w-0 flex-col rounded-[var(--radius-xl)] bg-[var(--bg-surface)] p-4"
    :aria-label="translate('策略组')"
  >
    <div
      class="aw-cream-card-heading mb-3 flex h-8 shrink-0 items-center justify-between gap-2"
    >
      <h2 class="flex min-w-0 shrink-0 items-center text-xs font-semibold">
        <button
          type="button"
          class="focus-ring flex items-center gap-2 rounded-[var(--radius-md)] px-1 py-0.5 text-left transition-colors hover:bg-[var(--button-secondary-hover)]"
          :title="translate('打开策略组面板')"
          :aria-label="translate('打开策略组面板')"
          :disabled="!isRunning || !groups.length"
          @click="openWorkbench()"
        >
          <Layers :size="16" class="text-[var(--text-secondary)]" />{{
            translate("策略组")
          }}<span
            class="rounded-full bg-[var(--bg-inset)] px-2 py-0.5 text-[11px] tabular-nums text-[var(--text-secondary)]"
            >{{ proxies ? groups.length : "—" }}</span
          >
        </button>
        <CreamSticker kind="bag" class="aw-policy-bag ml-1" />
      </h2>
      <div class="flex min-w-0 flex-1 items-center justify-end gap-1.5">
        <button
          v-if="error"
          class="text-xs text-[var(--color-primary)]"
          @click="emit('refresh')"
        >
          {{ translate("重试") }}
        </button>
        <input
          v-if="groupSearchOpen"
          id="control-proxy-group-search"
          ref="groupSearchInput"
          v-model="groupSearch"
          type="search"
          class="h-8 w-full min-w-0 max-w-44"
          :placeholder="translate('搜索策略组')"
          :aria-label="translate('按名称筛选策略组')"
          @keydown.esc.stop="closeGroupSearch"
        />
        <button
          ref="groupSearchToggle"
          type="button"
          class="focus-ring flex h-8 w-8 shrink-0 items-center justify-center rounded-full text-[var(--text-secondary)] transition-colors hover:bg-[var(--button-secondary-hover)]"
          :aria-label="
            groupSearchOpen
              ? translate('收起策略组搜索')
              : translate('搜索策略组')
          "
          :title="
            groupSearchOpen
              ? translate('收起策略组搜索')
              : translate('搜索策略组')
          "
          :aria-expanded="groupSearchOpen"
          aria-controls="control-proxy-group-search"
          @click="toggleGroupSearch"
        >
          <X v-if="groupSearchOpen" :size="16" />
          <Search v-else :size="16" />
        </button>
        <button
          type="button"
          class="focus-ring flex h-8 w-8 shrink-0 items-center justify-center rounded-full text-[var(--text-secondary)] transition-colors hover:bg-[var(--button-secondary-hover)] disabled:opacity-45"
          :aria-label="translate('打开策略组面板')"
          :title="translate('打开策略组面板')"
          :disabled="!isRunning || !groups.length"
          @click="openWorkbench()"
        >
          <Maximize2 :size="15" />
        </button>
      </div>
    </div>
    <div
      v-if="error"
      role="alert"
      class="mb-2 rounded-[var(--radius-md)] bg-[var(--color-error-bg)] p-2 text-xs text-[var(--color-error)]"
    >
      {{ error }}
    </div>
    <div class="min-h-0 flex-1 space-y-2 overflow-y-auto">
      <button
        v-for="(group, index) in filteredGroups"
        :key="group.name"
        class="aw-proxy-group focus-ring flex w-full min-w-0 items-center gap-3 rounded-[var(--radius-lg)] bg-[var(--bg-inset)] px-3 py-2.5 text-left transition-colors hover:bg-[var(--button-secondary-hover)]"
        :aria-label="translate('查看策略组 {0}', group.name)"
        :data-direct="group.now?.toLowerCase() === 'direct'"
        @click="openWorkbench(group.name)"
      >
        <span
          class="flex size-8 shrink-0 items-center justify-center"
          aria-hidden="true"
        >
          <span
            v-if="group.region"
            class="aw-proxy-flag size-6 shrink-0"
            :data-region="group.region"
            :style="proxyGroupFlagStyle(group.region)"
          />
          <span
            v-else
            class="aw-proxy-initial grid size-6 place-items-center rounded-[var(--radius-md)] bg-[var(--button-secondary-bg)] text-xs font-bold text-[var(--text-secondary)]"
          >
            {{ activityInitial(group.name) }}
          </span>
        </span>
        <span class="min-w-0 flex-1"
          ><span class="block truncate text-sm font-semibold">{{
            group.name
          }}</span
          ><span
            class="mt-0.5 block truncate text-xs text-[var(--text-secondary)]"
            :title="currentNode(group.now)"
            >{{ currentNode(group.now) || translate("尚未选择节点") }}</span
          ></span
        >
        <span
          v-if="groupDelay(group.name) !== null"
          class="shrink-0 rounded-full px-2 py-0.5 text-[11px] font-medium tabular-nums"
          :class="delayPillClass(latencyTier(groupDelay(group.name)))"
        >
          {{ groupDelay(group.name) }} ms
        </span>
        <CreamSticker
          :kind="index % 3 === 0 ? 'panda' : 'koala'"
          class="aw-policy-animal"
        />
        <ChevronRight :size="15" class="shrink-0 text-[var(--text-tertiary)]" />
      </button>
      <div
        v-if="!filteredGroups.length"
        class="flex h-full min-h-36 items-center justify-center text-xs text-[var(--text-tertiary)]"
      >
        {{
          !isRunning
            ? translate("核心未运行")
            : error
              ? translate("策略组暂不可用")
              : groups.length
                ? translate("没有匹配的策略组")
                : proxies
                  ? translate("当前配置暂无策略组")
                  : translate("正在读取策略组…")
        }}
      </div>
    </div>
    <ControlProxyWorkbenchModal
      :open="workbenchOpen"
      :initial-group="workbenchInitialGroup"
      :is-running="isRunning"
      :proxies="proxies"
      :proxy-rates="proxyRates"
      :groups="groups"
      @close="workbenchOpen = false"
      @refresh="emit('refresh')"
      @notify="(message, type) => emit('notify', message, type)"
    />
  </section>
</template>
