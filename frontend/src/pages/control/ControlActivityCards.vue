<script setup lang="ts">
import { vSpotlight } from "@/directives/spotlight";
import GlassSelection from "@/components/ui/GlassSelection.vue";
import { displayLocale, translate } from "@/services/i18n";
import CreamSticker from "@/components/ui/CreamSticker.vue";
import Modal from "@/components/ui/Modal.vue";
import { computed, nextTick, onBeforeUnmount, ref, watch } from "vue";
import {
  ChartNoAxesColumn,
  Plus,
  RefreshCw,
  Search,
  Trash2,
  X,
} from "lucide-vue-next";
import { api } from "@/services/api";
import type {
  ClashConnection,
  ConnectionsSnapshot,
  ProxyMap,
} from "@/services/clash";
import type {
  TrafficInsightsDimension,
  TrafficInsightsDirection,
  TrafficInsightsResponse,
  TrafficInsightsRow,
} from "@/services/types";
import {
  activityInitial,
  connectionChain,
  connectionRuleSummary,
  connectionSource,
  connectionTarget,
  rememberConnections,
} from "@/utils/controlActivity";
import { formatBytes } from "@/utils/traffic";
import ControlProxyGroups from "./ControlProxyGroups.vue";
import ControlQuickRuleModal, {
  type QuickRuleCandidate,
} from "./ControlQuickRuleModal.vue";

const props = defineProps<{
  isRunning: boolean;
  snapshot: ConnectionsSnapshot | null;
  proxies: ProxyMap | null;
  proxyRates: Record<string, number>;
  connectionError: string;
  proxyError: string;
}>();
const emit = defineEmits<{
  refresh: [];
  notify: [message: string, type: "success" | "error" | "info"];
}>();

type ActivityTab = "connections" | "requests";
const activeTab = ref<ActivityTab>("connections");
const history = ref<ClashConnection[]>([]);
const routeDetail = ref<ClashConnection | null>(null);
const search = ref("");
const searchOpen = ref(false);
const searchInput = ref<HTMLInputElement | null>(null);
const searchToggle = ref<HTMLButtonElement | null>(null);

const insightsOpen = ref(false);
const insightSearch = ref("");
const insightDimension = ref<TrafficInsightsDimension>("domain");
const insightDirection = ref<TrafficInsightsDirection>("all");
const insights = ref<TrafficInsightsResponse | null>(null);
const insightsLoading = ref(false);
const insightsClearing = ref(false);
const insightsError = ref("");

const quickRuleOpen = ref(false);
const quickRuleCandidate = ref<QuickRuleCandidate | null>(null);

let insightsController: AbortController | null = null;
let insightsTimer: number | null = null;
let searchDebounceTimer: number | null = null;

const dimensionOptions = computed<
  { value: TrafficInsightsDimension; label: string }[]
>(() => [
  { value: "domain", label: translate("按域名") },
  { value: "source", label: translate("按来源") },
  { value: "ip", label: translate("按 IP") },
  { value: "outbound", label: translate("按出口") },
]);

const directionOptions = computed<
  { value: TrafficInsightsDirection; label: string }[]
>(() => [
  { value: "all", label: translate("全部") },
  { value: "proxy", label: translate("代理") },
  { value: "direct", label: translate("直连") },
  ...(insights.value?.summary.blocked_connections ||
  insightDirection.value === "block"
    ? [{ value: "block" as const, label: translate("拦截") }]
    : []),
]);

const activeIDs = computed(
  () => new Set(props.snapshot?.connections.map((item) => item.id)),
);
const connections = computed(() =>
  activeTab.value === "requests"
    ? history.value
    : props.snapshot?.connections || [],
);
const filteredConnections = computed(() => {
  const keyword = search.value.trim().toLowerCase();
  if (!keyword) return connections.value;
  return connections.value.filter((connection) =>
    [
      connectionSource(connection),
      connection.metadata.processPath,
      connection.metadata.sourceIP,
      connectionTarget(connection),
      connection.metadata.destinationIP,
      ...(connection.chains || []),
      connection.rule,
    ]
      .filter(Boolean)
      .join(" ")
      .toLowerCase()
      .includes(keyword),
  );
});

const insightRows = computed(() => insights.value?.rows || []);
const tabs = computed(() => [
  {
    id: "connections" as const,
    label: translate("实时连接"),
    shortLabel: translate("实时"),
    count: props.snapshot?.connections.length ?? "—",
    title: translate("当前活动连接"),
  },
  {
    id: "requests" as const,
    label: translate("最近请求"),
    shortLabel: translate("最近"),
    count: history.value.length,
    title: translate("本页最近观测到的连接，保留 200 条"),
  },
]);

const emptyInsightsMessage = computed(() => {
  if (!props.isRunning) return translate("核心未运行");
  if (insightsLoading.value && !insights.value) return translate("加载中");
  return insightSearch.value.trim() || insightDirection.value !== "all"
    ? translate("没有匹配的聚合记录")
    : translate("暂无聚合流量记录");
});

const emptyMessage = computed(() => {
  if (!props.isRunning) return translate("核心未运行");
  return connections.value.length
    ? translate("没有匹配的连接")
    : activeTab.value === "requests"
      ? translate("等待新的连接记录")
      : translate("暂无活动连接");
});

const timeLabel = (value: string | number) => {
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? "—"
    : date.toLocaleTimeString(displayLocale.value, { hour12: false });
};

function stopInsightsPolling() {
  if (insightsTimer !== null) {
    window.clearInterval(insightsTimer);
    insightsTimer = null;
  }
  if (searchDebounceTimer !== null) {
    window.clearTimeout(searchDebounceTimer);
    searchDebounceTimer = null;
  }
  insightsController?.abort();
  insightsController = null;
  insightsLoading.value = false;
}

async function fetchInsights(silent = false) {
  if (!props.isRunning || !insightsOpen.value) {
    insights.value = null;
    insightsError.value = "";
    return;
  }
  insightsController?.abort();
  const controller = new AbortController();
  insightsController = controller;
  if (!silent) insightsLoading.value = true;
  try {
    const resp = await api.getTrafficInsights(
      {
        dimension: insightDimension.value,
        direction: insightDirection.value,
        search: insightSearch.value.trim() || undefined,
        limit: 100,
      },
      controller.signal,
    );
    if (controller.signal.aborted) return;
    insights.value = resp;
    insightsError.value = "";
  } catch (err: any) {
    if (controller.signal.aborted || err?.name === "AbortError") return;
    insightsError.value = err?.message || translate("流量聚合加载失败");
  } finally {
    if (insightsController === controller) {
      insightsController = null;
      insightsLoading.value = false;
    }
  }
}

function syncInsightsPolling() {
  stopInsightsPolling();
  insights.value = null;
  insightsError.value = "";
  if (!insightsOpen.value || !props.isRunning) return;
  void fetchInsights(false);
  insightsTimer = window.setInterval(() => {
    if (!insightsController && !insightsClearing.value)
      void fetchInsights(true);
  }, 4000);
}

async function clearInsights() {
  if (insightsClearing.value || !props.isRunning) return;
  insightsClearing.value = true;
  try {
    await api.resetTrafficInsights();
    insights.value = null;
    emit("notify", translate("已清空当前会话的流量聚合记录"), "success");
    await fetchInsights(false);
  } catch (err: any) {
    emit(
      "notify",
      translate("清空聚合记录失败: {0}", err?.message || ""),
      "error",
    );
  } finally {
    insightsClearing.value = false;
  }
}

function canQuickRuleConnection(connection: ClashConnection): boolean {
  return Boolean(
    connection.metadata.host ||
    connection.metadata.destinationIP ||
    connection.metadata.sourceIP,
  );
}

function openQuickRuleFromConnection(connection: ClashConnection) {
  quickRuleCandidate.value = {
    preferredType:
      !connection.metadata.host && !connection.metadata.destinationIP
        ? "source_ip_cidr"
        : undefined,
    domain: connection.metadata.host || undefined,
    ip: connection.metadata.destinationIP || undefined,
    sourceIP: connection.metadata.sourceIP || undefined,
    currentRule: connection.rule || undefined,
    currentOutbound: connection.chains?.[0] || undefined,
  };
  quickRuleOpen.value = true;
}

function canQuickRuleInsight(row: TrafficInsightsRow): boolean {
  return Boolean(row.sample_domain || row.sample_ip || row.sample_source_ip);
}

function openQuickRuleFromInsight(row: TrafficInsightsRow) {
  quickRuleCandidate.value = {
    // Process and inbound buckets only carry an example device address.
    preferredType:
      row.dimension === "source" && row.key.startsWith("ip:")
        ? "source_ip_cidr"
        : row.dimension === "ip"
          ? "ip_cidr"
          : undefined,
    currentDirection: row.latest_match?.direction,
    domain: row.sample_domain || undefined,
    ip: row.sample_ip || undefined,
    sourceIP: row.sample_source_ip || undefined,
    currentRule: row.latest_match?.rule || undefined,
    currentOutbound:
      row.latest_match?.outbound || row.exits?.[0]?.outbound || undefined,
  };
  quickRuleOpen.value = true;
}

function formatExitsTooltip(row: TrafficInsightsRow): string {
  const parts: string[] = [];
  if (row.exits?.length) {
    parts.push(
      row.exits
        .map(
          (exit) =>
            `${exit.outbound} (${exit.connections}, ${formatBytes(exit.download_bytes + exit.upload_bytes)})`,
        )
        .join(" / "),
    );
  }
  if (row.latest_match?.rule) {
    parts.push(`${translate("命中规则")}: ${row.latest_match.rule}`);
  }
  return parts.join(" · ");
}

function closeSearch() {
  searchOpen.value = false;
  search.value = "";
  searchToggle.value?.focus();
}
async function toggleSearch() {
  if (searchOpen.value) {
    closeSearch();
    return;
  }
  searchOpen.value = true;
  await nextTick();
  searchInput.value?.focus();
}
function navigateTabs(event: KeyboardEvent, id: ActivityTab) {
  const keys = ["ArrowLeft", "ArrowRight", "Home", "End"];
  if (!keys.includes(event.key)) return;
  event.preventDefault();
  const index = tabs.value.findIndex((tab) => tab.id === id);
  const next =
    event.key === "Home"
      ? 0
      : event.key === "End"
        ? tabs.value.length - 1
        : (index + (event.key === "ArrowRight" ? 1 : -1) + tabs.value.length) %
          tabs.value.length;
  activeTab.value = tabs.value[next].id;
  document.getElementById(`control-tab-${activeTab.value}`)?.focus();
}

watch(
  () => props.snapshot,
  (snapshot) => {
    if (snapshot)
      history.value = rememberConnections(history.value, snapshot.connections);
  },
);
watch(
  () => props.isRunning,
  (running) => {
    if (running) history.value = [];
  },
);
watch(
  [insightsOpen, () => props.isRunning, insightDimension, insightDirection],
  syncInsightsPolling,
);
watch(insightSearch, () => {
  if (!insightsOpen.value || !props.isRunning) return;
  if (searchDebounceTimer !== null) window.clearTimeout(searchDebounceTimer);
  searchDebounceTimer = window.setTimeout(() => {
    void fetchInsights(true);
  }, 200);
});
onBeforeUnmount(() => {
  stopInsightsPolling();
});
</script>

<template>
  <div
    class="aw-dashboard-lists grid auto-rows-[340px] items-stretch gap-4 md:grid-cols-2"
  >
    <section
      v-spotlight
      class="aw-card aw-activity-card flex min-h-0 min-w-0 flex-col rounded-[var(--radius-xl)] bg-[var(--bg-surface)] p-4"
      :aria-label="translate('连接记录')"
    >
      <div
        class="aw-activity-toolbar flex shrink-0 flex-wrap items-center gap-2"
      >
        <div
          class="aw-inset-focus flex min-w-0 flex-1 items-center gap-1 overflow-x-auto"
        >
          <div
            class="aw-activity-tabs flex shrink-0 gap-1"
            role="tablist"
            :aria-label="translate('连接记录')"
          >
            <button
              v-for="tab in tabs"
              :id="`control-tab-${tab.id}`"
              :key="tab.id"
              type="button"
              role="tab"
              :aria-selected="activeTab === tab.id"
              :aria-label="`${tab.label} ${tab.count}`"
              :aria-controls="`control-activity-${tab.id}`"
              :tabindex="activeTab === tab.id ? 0 : -1"
              :title="tab.title"
              class="focus-ring flex h-8 shrink-0 items-center gap-1.5 rounded-full bg-[var(--bg-inset)] px-3 text-xs font-semibold text-[var(--text-secondary)]"
              @click="activeTab = tab.id"
              @keydown="navigateTabs($event, tab.id)"
            >
              <span class="aw-activity-label">{{ tab.label }}</span>
              <span class="aw-activity-short">{{ tab.shortLabel }}</span>
              <span class="aw-activity-count tabular-nums">{{
                tab.count
              }}</span>
            </button>
            <GlassSelection :active="activeTab" />
          </div>
          <button
            id="control-tab-insights"
            type="button"
            aria-haspopup="dialog"
            :aria-label="translate('流量聚合')"
            :aria-expanded="insightsOpen"
            :title="translate('按域名、来源、IP 与出口聚合内存连接统计')"
            class="aw-insights-trigger focus-ring inline-flex h-[26px] shrink-0 items-center justify-center gap-1 rounded-full bg-[var(--bg-subtle)] px-1 text-xs font-medium text-[var(--text-secondary)] hover:bg-[var(--button-secondary-hover)] sm:px-2"
            @click="insightsOpen = true"
          >
            <ChartNoAxesColumn :size="14" aria-hidden="true" />
            <span>{{ translate("流量聚合") }}</span>
          </button>
        </div>
        <input
          v-if="searchOpen"
          id="control-connection-search"
          ref="searchInput"
          v-model="search"
          type="search"
          class="h-8 w-2/5 min-w-0 max-w-48 shrink-0"
          :placeholder="translate('搜索连接')"
          :aria-label="translate('筛选连接记录')"
          @keydown.esc.stop="closeSearch"
        />
        <button
          ref="searchToggle"
          type="button"
          class="focus-ring flex h-8 w-8 shrink-0 items-center justify-center rounded-full text-[var(--text-secondary)] transition-colors hover:bg-[var(--button-secondary-hover)]"
          :aria-label="
            searchOpen ? translate('收起连接搜索') : translate('搜索连接')
          "
          :title="
            searchOpen ? translate('收起连接搜索') : translate('搜索连接')
          "
          :aria-expanded="searchOpen"
          aria-controls="control-connection-search"
          @click="toggleSearch"
        >
          <X v-if="searchOpen" :size="16" />
          <Search v-else :size="16" />
        </button>
      </div>

      <Modal
        :open="insightsOpen"
        :title="translate('流量聚合')"
        size="xl"
        :close-on-escape="!quickRuleOpen"
        @close="insightsOpen = false"
      >
        <template #actions>
          <button
            type="button"
            class="focus-ring inline-flex h-8 w-8 items-center justify-center rounded-full text-[var(--text-secondary)] hover:bg-[var(--button-secondary-hover)]"
            :title="translate('刷新聚合')"
            :aria-label="translate('刷新聚合')"
            :disabled="!isRunning || insightsLoading || insightsClearing"
            @click="fetchInsights(false)"
          >
            <RefreshCw :size="16" :class="insightsLoading && 'animate-spin'" />
          </button>
          <button
            type="button"
            class="focus-ring inline-flex h-8 w-8 items-center justify-center rounded-full text-[var(--text-secondary)] hover:bg-[var(--button-secondary-hover)] hover:text-[var(--color-error)]"
            :title="translate('清空聚合记录')"
            :aria-label="translate('清空聚合记录')"
            :disabled="!isRunning || insightsLoading || insightsClearing"
            @click="clearInsights"
          >
            <Trash2 :size="16" />
          </button>
        </template>
        <div class="mb-3 flex flex-wrap items-center gap-3 text-[13px]">
          <div class="aw-insight-filters aw-inset-focus">
            <button
              v-for="dim in dimensionOptions"
              :key="dim.value"
              type="button"
              class="focus-ring"
              :aria-pressed="insightDimension === dim.value"
              @click="insightDimension = dim.value"
            >
              {{ dim.label }}
            </button>
          </div>
          <div class="aw-insight-filters aw-inset-focus">
            <button
              v-for="dir in directionOptions"
              :key="dir.value"
              type="button"
              class="focus-ring"
              :aria-pressed="insightDirection === dir.value"
              @click="insightDirection = dir.value"
            >
              {{ dir.label }}
            </button>
          </div>
          <input
            v-model="insightSearch"
            type="search"
            class="ms-auto w-full md:w-52"
            :placeholder="translate('搜索')"
            :aria-label="translate('搜索')"
          />
        </div>
        <div
          v-if="insights && insights.summary.total_connections > 0"
          class="mb-3 flex flex-wrap items-center gap-x-5 gap-y-1 text-xs tabular-nums text-[var(--text-secondary)]"
          :title="
            insights.summary.evicted
              ? translate('内存桶已达上限，较早的冷门记录已被自动淘汰')
              : ''
          "
        >
          <span class="aw-activity-outbound" data-direction="proxy">
            {{ translate("代理") }}
            <strong>{{ formatBytes(insights.summary.proxy_bytes) }}</strong>
          </span>
          <span class="aw-activity-outbound" data-direction="direct">
            {{ translate("直连") }}
            <strong>{{ formatBytes(insights.summary.direct_bytes) }}</strong>
          </span>
        </div>
        <div
          v-if="insightsError"
          role="alert"
          class="mb-2 flex items-center justify-between gap-2 rounded-[var(--radius-md)] bg-[var(--color-error-bg)] p-2 text-xs text-[var(--color-error)]"
        >
          <span>{{ insightsError }}</span
          ><button class="shrink-0 underline" @click="fetchInsights(false)">
            {{ translate("重试") }}
          </button>
        </div>

        <div class="aw-activity-frame max-h-[55dvh] overscroll-contain">
          <table
            class="aw-activity-table aw-insights-table w-full table-fixed text-left text-[13px]"
          >
            <thead>
              <tr>
                <th scope="col" class="w-[30%]">{{ translate("分组") }}</th>
                <th scope="col" class="w-[32%]">
                  {{ translate("出口与命中规则") }}
                </th>
                <th scope="col" class="w-[10%] text-right">
                  {{ translate("连接") }}
                </th>
                <th scope="col" class="w-[16%] text-right">
                  {{ translate("流量") }}
                </th>
                <th scope="col" class="w-[12%] text-right">
                  {{ translate("规则") }}
                </th>
              </tr>
            </thead>
            <tbody>
              <tr v-for="row in insightRows" :key="row.key">
                <td :title="row.label">
                  <div class="flex min-w-0 items-center gap-1.5">
                    <span
                      class="min-w-0 wrap-anywhere font-medium md:truncate"
                      >{{ row.label }}</span
                    >
                    <span
                      v-if="row.active_connections > 0"
                      class="shrink-0 rounded-full bg-[var(--color-success-bg)] px-1.5 py-0.5 text-[11px] font-semibold tabular-nums text-[var(--color-success)]"
                      :title="translate('当前活跃连接数')"
                    >
                      {{ row.active_connections }}
                    </span>
                  </div>
                </td>
                <td :title="formatExitsTooltip(row)">
                  <div class="flex min-w-0 items-center gap-1">
                    <span
                      class="aw-activity-outbound truncate"
                      :data-direction="
                        row.latest_match?.direction || row.exits?.[0]?.direction
                      "
                    >
                      {{
                        row.latest_match?.outbound ||
                        row.exits?.[0]?.outbound ||
                        "—"
                      }}
                    </span>
                    <span
                      v-if="row.exits && row.exits.length > 1"
                      class="shrink-0 rounded bg-[var(--bg-inset)] px-1 text-[10px] tabular-nums text-[var(--text-tertiary)]"
                    >
                      +{{ row.exits.length - 1 }}
                    </span>
                  </div>
                  <div
                    v-if="row.latest_match?.rule"
                    class="wrap-anywhere text-xs text-[var(--text-tertiary)] md:truncate"
                  >
                    {{ row.latest_match.rule }}
                  </div>
                </td>
                <td class="text-right tabular-nums">
                  <span class="mr-1 md:hidden">{{ translate("连接") }}</span>
                  {{ row.connections }}
                </td>
                <td
                  class="text-right tabular-nums"
                  :title="`${translate('下载')} ${formatBytes(row.download_bytes)} · ${translate('上传')} ${formatBytes(row.upload_bytes)}`"
                >
                  <div>
                    {{ formatBytes(row.download_bytes + row.upload_bytes) }}
                  </div>
                  <div class="text-xs text-[var(--text-tertiary)]">
                    ↓{{ formatBytes(row.download_bytes) }}
                  </div>
                </td>
                <td class="text-right">
                  <button
                    v-if="canQuickRuleInsight(row)"
                    type="button"
                    class="focus-ring aw-activity-rule text-xs"
                    :title="translate('基于此项快速添加分流规则')"
                    @click="openQuickRuleFromInsight(row)"
                  >
                    <Plus :size="10" />{{ translate("规则") }}
                  </button>
                </td>
              </tr>
              <tr v-if="!insightRows.length">
                <td
                  colspan="5"
                  class="h-40 text-center text-[var(--text-tertiary)]"
                >
                  <CreamSticker
                    kind="fish"
                    class="mx-auto mb-1.5 block h-7 w-10"
                  />
                  {{
                    insightsError
                      ? translate("流量聚合暂不可用")
                      : emptyInsightsMessage
                  }}
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </Modal>
      <div
        :id="`control-activity-${activeTab}`"
        :aria-labelledby="`control-tab-${activeTab}`"
        role="tabpanel"
        tabindex="0"
        class="aw-activity-frame aw-activity-scroll mt-2 min-h-0 flex-1"
      >
        <div
          v-if="connectionError"
          role="alert"
          class="mb-2 flex items-center justify-between gap-2 rounded-[var(--radius-md)] bg-[var(--color-error-bg)] p-2 text-xs text-[var(--color-error)]"
        >
          <span>{{ connectionError }}</span
          ><button class="shrink-0 underline" @click="emit('refresh')">
            {{ translate("重试") }}
          </button>
        </div>
        <table
          class="aw-activity-table w-full table-fixed text-left text-[11px]"
        >
          <thead>
            <tr>
              <th scope="col" class="w-[17%]">{{ translate("来源") }}</th>
              <th scope="col" class="w-[23%]">{{ translate("目标") }}</th>
              <th scope="col" class="w-[30%]">{{ translate("出口与规则") }}</th>
              <th scope="col" class="w-[10%] text-right">
                {{ translate("下载") }}
              </th>
              <th scope="col" class="w-[10%] text-right">
                {{ translate("上传") }}
              </th>
              <th scope="col" class="w-[10%] text-right">
                {{ translate("操作") }}
              </th>
            </tr>
          </thead>
          <tbody>
            <tr
              v-for="connection in filteredConnections"
              :key="connection.id"
              class="aw-connection-row"
              :class="
                activeTab === 'requests' &&
                !activeIDs.has(connection.id) &&
                'text-[var(--text-tertiary)]'
              "
            >
              <td
                class="tabular-nums"
                :title="
                  [
                    connection.metadata.processPath,
                    connection.metadata.sourceIP,
                    timeLabel(connection.start),
                  ]
                    .filter(Boolean)
                    .join(' · ')
                "
              >
                <div class="flex min-w-0 items-center gap-2">
                  <span
                    class="aw-activity-source-icon flex h-5 w-5 shrink-0 items-center justify-center rounded-md bg-[var(--button-secondary-bg)] text-[10px] font-bold"
                    >{{ activityInitial(connectionSource(connection)) }}</span
                  ><CreamSticker kind="fish" class="aw-activity-fish" /><span
                    class="truncate"
                    >{{ connectionSource(connection) }}</span
                  >
                </div>
              </td>
              <td
                class="aw-connection-target"
                :title="connectionTarget(connection)"
              >
                <div class="truncate">{{ connectionTarget(connection) }}</div>
              </td>
              <td class="aw-connection-route">
                <button
                  type="button"
                  class="aw-route-summary focus-ring block w-full min-w-0 rounded-md text-left hover:text-[var(--color-primary)]"
                  aria-haspopup="dialog"
                  :title="
                    [connectionChain(connection), connection.rule]
                      .filter(Boolean)
                      .join(' · ')
                  "
                  @click="routeDetail = connection"
                >
                  <span
                    class="aw-activity-outbound block truncate"
                    :data-direction="
                      connection.chains?.[0]
                        ? connection.chains[0].toLowerCase() === 'direct'
                          ? 'direct'
                          : 'proxy'
                        : undefined
                    "
                  >
                    {{ connection.chains?.[0] || "—" }}
                  </span>
                  <span
                    v-if="connection.rule"
                    class="block truncate text-[11px] text-[var(--text-tertiary)]"
                  >
                    {{ connectionRuleSummary(connection.rule) }}
                  </span>
                </button>
              </td>
              <td class="text-right tabular-nums">
                <span
                  class="aw-transfer-direction"
                  role="img"
                  :aria-label="translate('下载')"
                  >↓</span
                >
                {{ formatBytes(connection.download || 0) }}
              </td>
              <td class="text-right tabular-nums">
                <span
                  class="aw-transfer-direction"
                  role="img"
                  :aria-label="translate('上传')"
                  >↑</span
                >
                {{ formatBytes(connection.upload || 0) }}
              </td>
              <td class="text-right">
                <button
                  v-if="canQuickRuleConnection(connection)"
                  type="button"
                  class="focus-ring aw-activity-rule text-[11px]"
                  :title="translate('基于此连接快速添加分流规则')"
                  @click="openQuickRuleFromConnection(connection)"
                >
                  <Plus :size="10" />{{ translate("规则") }}
                </button>
              </td>
            </tr>
            <tr v-if="!filteredConnections.length">
              <td
                colspan="6"
                class="h-44 text-center text-[var(--text-tertiary)]"
              >
                <CreamSticker kind="fish" class="aw-empty-fish" />
                {{
                  connectionError ? translate("连接记录暂不可用") : emptyMessage
                }}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>
    <ControlProxyGroups
      :is-running="isRunning"
      :proxies="proxies"
      :proxy-rates="proxyRates"
      :error="proxyError"
      @refresh="emit('refresh')"
      @notify="(message, type) => emit('notify', message, type)"
    />
    <Modal
      v-if="routeDetail"
      open
      :title="translate('出口与规则')"
      @close="routeDetail = null"
    >
      <dl class="grid gap-3 text-sm [overflow-wrap:anywhere]">
        <div>
          <dt class="text-xs text-[var(--text-secondary)]">
            {{ translate("目标") }}
          </dt>
          <dd>{{ connectionTarget(routeDetail) }}</dd>
        </div>
        <div>
          <dt class="text-xs text-[var(--text-secondary)]">
            {{ translate("出口") }}
          </dt>
          <dd>{{ connectionChain(routeDetail) || "—" }}</dd>
        </div>
        <div>
          <dt class="text-xs text-[var(--text-secondary)]">
            {{ translate("命中规则") }}
          </dt>
          <dd>{{ routeDetail.rule || "—" }}</dd>
        </div>
      </dl>
    </Modal>
    <ControlQuickRuleModal
      :open="quickRuleOpen"
      :candidate="quickRuleCandidate"
      @close="quickRuleOpen = false"
      @applied="
        () => {
          emit('refresh');
          if (insightsOpen) void fetchInsights(false);
        }
      "
      @notify="(message, type) => emit('notify', message, type)"
    />
  </div>
</template>

<style scoped>
.aw-activity-card {
  container: activity / inline-size;
}
.aw-activity-short,
.aw-transfer-direction {
  display: none;
}
@container activity (width < 43rem) {
  .aw-activity-toolbar input {
    order: 1;
    flex-basis: 100%;
    max-width: none;
  }
}
@container activity (width < 30rem) {
  .aw-activity-label {
    display: none;
  }
  .aw-activity-short {
    display: inline;
  }
}
@container activity (width < 21rem) {
  .aw-insights-trigger:lang(en) {
    width: 2rem;
  }
  .aw-insights-trigger:lang(en) span {
    display: none;
  }
}
.aw-activity-frame {
  overflow: auto;
  border: 1px solid var(--border-card);
  border-radius: var(--radius-control);
  background: var(--bg-surface);
  scrollbar-width: thin;
}
.aw-activity-table {
  border-collapse: separate;
  border-spacing: 0;
}
/* Keep the glass backdrop pinned with the labels as rows scroll underneath. */
.aw-activity-table thead {
  position: sticky;
  top: 0;
  z-index: 1;
  background: var(--bg-inset);
}
.aw-activity-table th {
  color: var(--text-secondary);
  padding: 8px;
  font-size: 0.75rem;
  font-weight: 600;
  border-bottom: 1px solid var(--border-divider);
}
.aw-activity-table td {
  padding: 6px 8px;
}
.aw-activity-table :where(tr + tr) td {
  border-top: 1px solid var(--border-divider);
}
@container activity (width >= 40rem) {
  .aw-connection-row td {
    height: 42px;
  }
}
@container activity (40rem <= width < 50rem) {
  .aw-activity-scroll :is(th, td) {
    padding-inline: 5px;
  }
}
@container activity (width < 40rem) {
  .aw-activity-scroll thead {
    display: none;
  }
  .aw-connection-row {
    display: grid;
    grid-auto-flow: column;
    grid-template-columns: minmax(0, 1fr) auto;
    grid-template-rows: repeat(3, auto);
    align-items: center;
    gap: 2px 10px;
    padding: 6px 10px;
    font-size: 0.75rem;
  }
  .aw-connection-row + .aw-connection-row {
    border-top: 1px solid var(--border-divider);
  }
  .aw-connection-row td {
    min-width: 0;
    padding: 0;
    border: 0;
  }
  .aw-connection-target {
    grid-area: 1 / 1;
    font-weight: 600;
  }
  .aw-connection-row td:last-child {
    grid-area: 1 / 2;
  }
  .aw-route-summary {
    display: flex;
    align-items: center;
    gap: 6px;
  }
  .aw-route-summary .aw-activity-outbound {
    flex: none;
    max-width: 60%;
  }
  .aw-transfer-direction {
    display: inline;
    color: var(--text-tertiary);
  }
}
.aw-insights-table th {
  padding: 9px 12px;
}
.aw-insights-table td {
  padding: 10px 12px;
}
.aw-activity-rule {
  display: inline-flex;
  align-items: center;
  gap: 3px;
  padding: 4px 6px;
  border-radius: var(--radius-thumb);
  color: var(--color-primary);
  white-space: nowrap;
}
.aw-activity-rule:hover {
  background: var(--color-primary-bg);
}
.aw-insight-filters {
  display: flex;
  flex-wrap: wrap;
  gap: 2px;
  padding: 3px;
  border-radius: var(--radius-control);
  background: var(--bg-inset);
}
.aw-insight-filters button {
  padding: 5px 9px;
  border-radius: var(--radius-thumb);
  color: var(--text-secondary);
}
.aw-insight-filters button:hover {
  background: var(--bg-hover);
}
.aw-insight-filters button[aria-pressed="true"] {
  background: var(--accent-amber-soft);
  color: var(--text-primary);
  font-weight: 600;
}
.aw-activity-outbound[data-direction]::before {
  content: "";
  display: inline-block;
  width: 6px;
  height: 6px;
  margin-inline-end: 6px;
  border-radius: 50%;
  background: var(--accent-blue);
  vertical-align: 2px;
}
.aw-activity-outbound[data-direction="direct"]::before {
  background: var(--color-success);
}
.aw-activity-outbound[data-direction="block"]::before {
  background: var(--color-error);
}
@media (width < 48rem) {
  .aw-insight-filters {
    width: 100%;
  }
  .aw-insight-filters button {
    flex: 1 0 auto;
    padding-inline: 5px;
  }
  .aw-insights-table thead {
    display: none;
  }
  .aw-insights-table tr {
    display: grid;
    grid-template-columns: minmax(0, 1fr) auto auto;
    align-items: center;
    gap: 6px;
    padding: 12px;
  }
  .aw-insights-table tr + tr {
    border-top: 1px solid var(--border-divider);
  }
  .aw-insights-table td {
    min-width: 0;
    padding: 0;
    border: 0;
  }
  .aw-insights-table td:nth-child(-n + 2) {
    grid-column: 1 / -1;
  }
  .aw-insights-table td:nth-child(3) {
    text-align: left;
  }
}
</style>
