<script setup lang="ts">
import GlassSelection from "@/components/ui/GlassSelection.vue";
import { displayLocale, translate } from "@/services/i18n";
import { computed, nextTick, onMounted, reactive, ref, watch } from "vue";
import PageHeader from "@/components/layout/PageHeader.vue";
import Button from "@/components/ui/Button.vue";
import { useHashTab } from "@/composables/useHashTab";
import { useRealtimeSocket } from "@/composables/useRealtimeSocket";
import { api } from "@/services/api";
import type { CoreLogEntry, ToolLogEntry, WSEvent } from "@/services/types";

const logSources = {
  core: {
    label: translate("核心日志"),
    description: translate("内嵌核心的入站、出站、路由与 DNS 日志。"),
    levels: [
      "all",
      "trace",
      "debug",
      "info",
      "warn",
      "error",
      "fatal",
      "panic",
    ],
  },
  tool: {
    label: translate("应用日志"),
    description: translate(
      "Ackwrap 的配置管理、订阅同步、定时任务与核心启停日志。",
    ),
    levels: ["all", "info", "error"],
  },
} as const;
const logTabs = ["core", "tool"] as const;
type LogTab = (typeof logTabs)[number];
type LogFilter = (typeof logSources)[LogTab]["levels"][number];
interface DisplayLogEntry {
  key: string;
  time: number;
  level: string;
  line: string;
}
interface ClearContext<T> {
  clearedIdentities: Set<string>;
  events: T[];
}

const retainedLogLimit = 1000;
const { activeTab, selectTab } = useHashTab<LogTab>(logTabs, "core");
const activeSource = computed(() => logSources[activeTab.value]);
const coreLogs = ref<CoreLogEntry[]>([]);
const toolLogs = ref<ToolLogEntry[]>([]);
const logFilter = ref<LogFilter>("all");
const autoScroll = ref(true);
const loadingTabs = reactive<Record<LogTab, boolean>>({
  core: true,
  tool: false,
});
const tabErrors = reactive<Record<LogTab, string>>({ core: "", tool: "" });
const requestGenerations: Record<LogTab, number> = { core: 0, tool: 0 };
const clearingTabs = reactive<Record<LogTab, boolean>>({
  core: false,
  tool: false,
});
let coreClearContext: ClearContext<CoreLogEntry> | null = null;
let toolClearContext: ClearContext<ToolLogEntry> | null = null;
const logPanel = ref<HTMLDivElement | null>(null);
const loading = computed(() => loadingTabs[activeTab.value]);
const error = computed(() => tabErrors[activeTab.value]);
const clearing = computed(() => clearingTabs[activeTab.value]);
const displayLogs = computed<DisplayLogEntry[]>(() => {
  if (activeTab.value === "core") {
    return coreLogs.value
      .filter(
        (item) => logFilter.value === "all" || item.level === logFilter.value,
      )
      .map((item) => ({
        key: coreLogIdentity(item),
        time: item.time,
        level: item.level,
        line: item.line,
      }));
  }
  return toolLogs.value
    .filter(
      (item) => logFilter.value === "all" || item.level === logFilter.value,
    )
    .map((item) => ({
      key: toolLogIdentity(item),
      time: item.time,
      level: item.level,
      line: `[${item.tag}] ${item.message}`,
    }));
});
const cachedCount = computed(() =>
  activeTab.value === "core" ? coreLogs.value.length : toolLogs.value.length,
);
const formatTime = (value: number) =>
  value
    ? new Date(value).toLocaleTimeString(displayLocale.value, {
        hourCycle: "h23",
      })
    : "--:--:--";

function coreLogIdentity(item: CoreLogEntry) {
  return JSON.stringify([item.id, item.time, item.level, item.line]);
}

function toolLogIdentity(item: ToolLogEntry) {
  return JSON.stringify([
    item.id,
    item.time,
    item.level,
    item.tag,
    item.message,
  ]);
}

function logLevelClass(level: string) {
  switch (level) {
    case "warn":
      return "text-[var(--color-warning)]";
    case "error":
    case "fatal":
    case "panic":
      return "text-[var(--color-error)]";
    default:
      return "text-[var(--color-primary)]";
  }
}

function navigateTabs(event: KeyboardEvent, tab: LogTab) {
  let next: LogTab;
  switch (event.key) {
    case "ArrowLeft":
    case "ArrowRight":
      next = tab === "core" ? "tool" : "core";
      break;
    case "Home":
      next = "core";
      break;
    case "End":
      next = "tool";
      break;
    default:
      return;
  }
  event.preventDefault();
  document.getElementById(`logs-tab-${next}`)?.focus();
}

function mergeLogEntries<T extends { time: number }>(
  first: T[],
  second: T[],
  identity: (item: T) => string,
) {
  const seen = new Set<string>();
  return [...first, ...second]
    .filter((item) => {
      const key = identity(item);
      if (seen.has(key)) return false;
      seen.add(key);
      return true;
    })
    .sort((left, right) => left.time - right.time)
    .slice(-retainedLogLimit);
}

function invalidateLoad(tab: LogTab) {
  requestGenerations[tab]++;
  loadingTabs[tab] = false;
}

async function loadLogs(tab: LogTab = activeTab.value) {
  const generation = ++requestGenerations[tab];
  loadingTabs[tab] = true;
  tabErrors[tab] = "";
  try {
    if (tab === "core") {
      const existingIdentities = new Set(coreLogs.value.map(coreLogIdentity));
      const snapshot = await api.getCoreLogs(retainedLogLimit);
      if (generation !== requestGenerations[tab]) return;
      const liveEntries = coreLogs.value.filter(
        (entry) => !existingIdentities.has(coreLogIdentity(entry)),
      );
      coreLogs.value = mergeLogEntries(snapshot, liveEntries, coreLogIdentity);
    } else {
      const existingIdentities = new Set(toolLogs.value.map(toolLogIdentity));
      const snapshot = await api.getToolLogs(retainedLogLimit);
      if (generation !== requestGenerations[tab]) return;
      const liveEntries = toolLogs.value.filter(
        (entry) => !existingIdentities.has(toolLogIdentity(entry)),
      );
      toolLogs.value = mergeLogEntries(snapshot, liveEntries, toolLogIdentity);
    }
  } catch (e: any) {
    if (generation === requestGenerations[tab])
      tabErrors[tab] = e.message || translate("日志加载失败");
  } finally {
    if (generation === requestGenerations[tab]) loadingTabs[tab] = false;
  }
  if (
    generation === requestGenerations[tab] &&
    activeTab.value === tab &&
    autoScroll.value
  )
    await scrollToLatest();
}

async function clearLogs() {
  const tab = activeTab.value;
  if (clearingTabs[tab]) return;
  invalidateLoad(tab);
  clearingTabs[tab] = true;
  tabErrors[tab] = "";
  try {
    if (tab === "core") {
      coreClearContext = {
        clearedIdentities: new Set(coreLogs.value.map(coreLogIdentity)),
        events: [],
      };
      await api.clearCoreLogs();
      const context = coreClearContext;
      coreClearContext = null;
      coreLogs.value = mergeLogEntries(
        [],
        context.events.filter(
          (entry) => !context.clearedIdentities.has(coreLogIdentity(entry)),
        ),
        coreLogIdentity,
      );
    } else {
      toolClearContext = {
        clearedIdentities: new Set(toolLogs.value.map(toolLogIdentity)),
        events: [],
      };
      await api.clearToolLogs();
      const context = toolClearContext;
      toolClearContext = null;
      toolLogs.value = mergeLogEntries(
        [],
        context.events.filter(
          (entry) => !context.clearedIdentities.has(toolLogIdentity(entry)),
        ),
        toolLogIdentity,
      );
    }
    await loadLogs(tab);
  } catch (e: any) {
    tabErrors[tab] = e.message || translate("日志清空失败");
  } finally {
    if (tab === "core") coreClearContext = null;
    else toolClearContext = null;
    clearingTabs[tab] = false;
  }
}

const { connected } = useRealtimeSocket((event: WSEvent) => {
  if (event.type === "core.log") {
    const entry = event.data as CoreLogEntry;
    if (!entry?.line) return;
    coreClearContext?.events.push(entry);
    coreLogs.value = mergeLogEntries(coreLogs.value, [entry], coreLogIdentity);
  } else if (event.type === "tool.log") {
    const entry = event.data as ToolLogEntry;
    if (!entry?.message) return;
    toolClearContext?.events.push(entry);
    toolLogs.value = mergeLogEntries(toolLogs.value, [entry], toolLogIdentity);
  }
});
const hasConnected = ref(connected.value);
const reconnectingAfterDisconnect = ref(false);
const connectionLabel = computed(() => {
  if (connected.value) return translate("实时连接正常");
  if (hasConnected.value) return translate("实时连接已断开，正在重连…");
  return translate("正在建立实时连接…");
});

watch(connected, (isConnected, wasConnected) => {
  if (!isConnected && wasConnected) {
    reconnectingAfterDisconnect.value = true;
    return;
  }
  if (!isConnected) return;
  hasConnected.value = true;
  if (!reconnectingAfterDisconnect.value) return;
  reconnectingAfterDisconnect.value = false;
  void Promise.allSettled([loadLogs("core"), loadLogs("tool")]);
});

async function scrollToLatest() {
  await nextTick();
  if (logPanel.value) logPanel.value.scrollTop = logPanel.value.scrollHeight;
}

async function toggleAutoScroll() {
  if (autoScroll.value) {
    autoScroll.value = false;
    return;
  }
  autoScroll.value = true;
  await scrollToLatest();
}

function pauseAutoScroll() {
  autoScroll.value = false;
}

function handleLogScroll() {
  const panel = logPanel.value;
  if (
    autoScroll.value &&
    panel &&
    panel.scrollHeight - panel.scrollTop - panel.clientHeight > 24
  )
    autoScroll.value = false;
}

watch(displayLogs, () => {
  if (autoScroll.value) void scrollToLatest();
});
watch(activeTab, (tab, previousTab) => {
  invalidateLoad(previousTab);
  logFilter.value = "all";
  void loadLogs(tab);
});
onMounted(() => void loadLogs());
</script>

<template>
  <div class="space-y-3 sm:space-y-4">
    <PageHeader :title="translate('日志')" />
    <section
      class="rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-3 shadow-[var(--shadow-card)] sm:p-5"
    >
      <div
        class="mb-2.5 flex flex-wrap items-center justify-between gap-2 sm:mb-4 sm:gap-3"
      >
        <div
          class="flex min-w-0 items-center gap-1.5 overflow-x-auto sm:gap-2"
          role="tablist"
          :aria-label="translate('日志来源')"
        >
          <button
            v-for="tab in logTabs"
            :id="`logs-tab-${tab}`"
            :key="tab"
            type="button"
            class="aw-filter-chip focus-ring"
            :class="{ active: activeTab === tab }"
            role="tab"
            :aria-selected="activeTab === tab"
            :tabindex="activeTab === tab ? 0 : -1"
            @click="selectTab(tab)"
            @keydown="navigateTabs($event, tab)"
          >
            {{ logSources[tab].label }}
          </button>
          <GlassSelection :active="activeTab" />
        </div>
        <div
          class="flex min-w-0 max-w-full flex-wrap items-center gap-1.5 sm:gap-2"
        >
          <div
            class="aw-scroll-rail flex max-w-full flex-nowrap items-center gap-1.5 overflow-x-auto pb-0.5 sm:flex-wrap sm:gap-2 sm:overflow-visible sm:pb-0"
            role="group"
            :aria-label="translate('日志级别')"
          >
            <button
              v-for="item in activeSource.levels"
              :key="item"
              type="button"
              class="aw-filter-chip focus-ring"
              :class="{ active: logFilter === item }"
              :aria-pressed="logFilter === item"
              @click="logFilter = item"
            >
              {{ item === "all" ? translate("全部") : item }}
            </button>
          </div>
          <Button
            size="sm"
            :variant="autoScroll ? 'primary' : 'secondary'"
            :aria-pressed="autoScroll"
            @click="toggleAutoScroll"
          >
            {{ autoScroll ? translate("跟随中") : translate("跟随") }}
          </Button>
          <Button size="sm" @click="loadLogs()">{{ translate("刷新") }}</Button>
          <Button
            size="sm"
            variant="danger"
            :aria-label="translate('清空 {0}', activeSource.label)"
            :loading="clearing"
            @click="clearLogs"
          >
            {{ translate("清空") }}
          </Button>
        </div>
      </div>
      <div
        class="mb-2 flex flex-wrap items-center gap-x-2 gap-y-1 text-[11px] leading-snug text-[var(--text-tertiary)] sm:mb-3 sm:gap-2 sm:text-xs sm:leading-normal"
      >
        <p class="w-full">{{ activeSource.description }}</p>
        <span
          >{{ translate("已缓存") }} {{ cachedCount }}
          {{ translate("行") }}</span
        >
        <span
          >{{ translate("当前显示") }} {{ displayLogs.length }}
          {{ translate("行") }}</span
        >
        <span
          :class="
            connected
              ? 'text-[var(--color-success)]'
              : hasConnected
                ? 'text-[var(--color-error)]'
                : 'text-[var(--text-tertiary)]'
          "
        >
          {{ connectionLabel }}
        </span>
        <span v-if="error" class="text-[var(--color-error)]">{{ error }}</span>
      </div>
      <div
        ref="logPanel"
        class="max-h-[calc(100dvh-235px)] min-h-[300px] overflow-y-auto rounded-lg border border-[var(--border-default)] bg-[var(--bg-inset)] p-2.5 font-mono text-xs text-[var(--text-tertiary)] sm:max-h-[calc(100dvh-260px)] sm:min-h-0 sm:p-3"
        role="tabpanel"
        :aria-labelledby="`logs-tab-${activeTab}`"
        tabindex="0"
        @scroll.passive="handleLogScroll"
        @selectstart="pauseAutoScroll"
      >
        <div v-if="loading" class="py-8 text-center">
          {{ translate("加载日志...") }}
        </div>
        <div v-else-if="!displayLogs.length" class="py-8 text-center">
          {{
            cachedCount
              ? translate("没有符合当前级别的日志")
              : translate("暂无{0}", activeSource.label)
          }}
        </div>
        <div
          v-for="item in displayLogs"
          v-else
          :key="item.key"
          class="aw-log-row flex flex-col gap-0.5 border-b border-[var(--border-light)]/50 py-1 text-[11.5px] leading-[1.45] whitespace-pre-wrap break-words sm:grid sm:grid-cols-[82px_58px_minmax(0,1fr)] sm:gap-2 sm:border-b-0 sm:py-0.5 sm:text-xs sm:leading-normal sm:break-all"
        >
          <span
            class="flex items-center gap-2 text-[11px] sm:contents sm:text-xs"
          >
            <span class="text-[var(--text-muted)]">{{
              formatTime(item.time)
            }}</span>
            <span :class="logLevelClass(item.level)">
              {{ item.level }}
            </span>
          </span>
          <span class="text-[var(--text-secondary)]">{{ item.line }}</span>
        </div>
      </div>
    </section>
  </div>
</template>
