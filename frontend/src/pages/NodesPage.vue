<script setup lang="ts">
import GlassSelection from "@/components/ui/GlassSelection.vue";
import { displayLocale, translate } from "@/services/i18n";
import {
  computed,
  defineAsyncComponent,
  onBeforeUnmount,
  onMounted,
  ref,
  watch,
} from "vue";
import { useRoute, useRouter } from "vue-router";
import {
  ChevronDown,
  Edit3,
  Eye,
  FolderKanban,
  Globe2,
  Layers,
  List,
  MoreHorizontal,
  Power,
  PowerOff,
  RefreshCw,
  Route as RouteIcon,
  Share2,
  SlidersHorizontal,
  Smile,
  Star,
  Tags,
  Trash2,
  Zap,
} from "lucide-vue-next";
import PageHeader from "@/components/layout/PageHeader.vue";
import { vSpotlight } from "@/directives/spotlight";
import NodeFlagName from "@/components/NodeFlagName.vue";
import Toast from "@/components/ui/Toast.vue";
import Modal from "@/components/ui/Modal.vue";
import ConfirmDialog from "@/components/ui/ConfirmDialog.vue";
import Pagination from "@/components/ui/Pagination.vue";
import { useAdaptiveActions } from "@/composables/useAdaptiveActions";
import { useHashTab } from "@/composables/useHashTab";
import { useNarrowViewport } from "@/composables/useNarrowViewport";
import NodeGroupsPanel from "./nodes/NodeGroupsPanel.vue";
import NodeBatchShareModal from "@/pages/nodes/NodeBatchShareModal.vue";
import NodeTracerouteModal from "@/pages/nodes/NodeTracerouteModal.vue";
import NodeExitIPModal from "@/pages/nodes/NodeExitIPModal.vue";
import { api } from "@/services/api";
import type {
  NodeBatchRenameRequest,
  NodeFacetItem,
  NodeItem,
  Subscription,
} from "@/services/types";
import { writeClipboardText } from "@/utils/clipboard";

const isNarrowViewport = useNarrowViewport();
const english = computed(() => displayLocale.value === "en");
const MobileNodeTable = defineAsyncComponent(
  () => import("./nodes/MobileNodeTable.vue"),
);
const NodePolicyPanel = defineAsyncComponent(
  () => import("./nodes/NodePolicyPanel.vue"),
);
const filtersOpen = ref(false);
const { activeTab, selectTab } = useHashTab(
  ["nodes", "node-groups", "policy"] as const,
  "nodes",
);

const headerRow = ref<HTMLElement | null>(null);
const summaryGroup = ref<HTMLElement | null>(null);
const actionsRow = ref<HTMLElement | null>(null);
const { actionsCollapsed, actionsOpen, chooseAction } = useAdaptiveActions(
  headerRow,
  summaryGroup,
  actionsRow,
  "node-actions",
);

const route = useRoute(),
  router = useRouter(),
  subscriptions = ref<Subscription[]>([]),
  nodes = ref<NodeItem[]>([]),
  flags = ref<Record<string, string>>({}),
  facetsTotal = ref(0),
  typeFacets = ref<NodeFacetItem[]>([]),
  subscriptionFacets = ref<NodeFacetItem[]>([]);
const total = ref(0),
  page = ref(1),
  pageSize = ref(50),
  loading = ref(false),
  loadError = ref(""),
  message = ref(""),
  keyword = ref(""),
  subscriptionID = ref(String(route.query.subscription_id || "")),
  typeFilter = ref(""),
  statusFilter = ref(""),
  enabledFilter = ref(""),
  preferredFilter = ref("");
const filterCount = computed(
  () =>
    [
      subscriptionID.value,
      typeFilter.value,
      statusFilter.value,
      enabledFilter.value,
      preferredFilter.value,
    ].filter(Boolean).length,
);
const detail = ref<NodeItem | null>(null),
  shareTargets = ref<Pick<NodeItem, "id" | "name">[]>([]),
  traceNode = ref<NodeItem | null>(null),
  exitIPNode = ref<NodeItem | null>(null),
  selected = ref(new Set<number>()),
  tcping = ref(new Set<string>()),
  tcpingLoading = ref(false),
  sharingNode = ref<number | null>(null),
  renameOpen = ref(false),
  renameMode = ref<"lines" | "replace" | "prefix" | "suffix">("prefix"),
  renameText = ref(""),
  findText = ref(""),
  replaceText = ref(""),
  deletion = ref<{ ids: number[]; name?: string } | null>(null),
  deleting = ref(false);
const toastType = ref<"success" | "error" | "info">("success"),
  selectedNodes = computed(() =>
    nodes.value.filter((n) => selected.value.has(n.id)),
  ),
  selectedIDs = computed(() => selectedNodes.value.map((n) => n.id)),
  totalPages = computed(() =>
    Math.max(1, Math.ceil(total.value / pageSize.value)),
  );
function show(s: string, type: "success" | "error" | "info" = "success") {
  toastType.value = type;
  message.value = s;
}
async function loadFacets() {
  try {
    const r = await api.getNodeFacets();
    facetsTotal.value = r.total;
    typeFacets.value = r.types;
    subscriptionFacets.value = r.subscriptions;
  } catch (e: any) {
    show(translate("筛选统计加载失败: {0}", e.message), "error");
  }
}
let loadVersion = 0;
let toggleVersion = 0;
let disposed = false;
onBeforeUnmount(() => {
  disposed = true;
  ++loadVersion;
});
async function loadFlags(items: NodeItem[], version: number) {
  try {
    const result = await api.inferNodeFlags(
      items.map(({ id, name, server }) => ({ key: String(id), name, server })),
    );
    if (version !== loadVersion) return;
    flags.value = Object.fromEntries(result.items.map((i) => [i.key, i.flag]));
  } catch (e: any) {
    if (version === loadVersion)
      show(translate("节点旗帜加载失败: {0}", e.message), "error");
  }
}
async function loadNodes() {
  if (disposed) return;
  const version = ++loadVersion;
  const toggles = toggleVersion;
  loading.value = true;
  loadError.value = "";
  // Never leave actions targeting rows from the previous filter.
  nodes.value = [];
  selected.value = new Set();
  flags.value = {};
  try {
    const r = await api.getNodes({
      subscription_id: subscriptionID.value
        ? Number(subscriptionID.value)
        : undefined,
      keyword: keyword.value,
      type: typeFilter.value,
      status: statusFilter.value,
      enabled:
        enabledFilter.value === "" ? undefined : enabledFilter.value === "true",
      preferred:
        preferredFilter.value === ""
          ? undefined
          : preferredFilter.value === "true",
      limit: pageSize.value,
      offset: (page.value - 1) * pageSize.value,
    });
    if (version !== loadVersion) return;
    // A write completed while this page was in flight. Its response may
    // have been computed before the change, including the filtered count.
    if (toggles !== toggleVersion) {
      void loadNodes();
      return;
    }
    nodes.value = r.items;
    total.value = r.total;
    if (page.value > totalPages.value) {
      page.value = totalPages.value;
      return;
    }
    if (r.items.length) void loadFlags(r.items, version);
    if (String(subscriptionID.value) !== (route.query.subscription_id || "")) {
      await router.replace({
        hash: route.hash,
        query: {
          ...route.query,
          subscription_id: subscriptionID.value || undefined,
        },
      });
    }
  } catch (e: any) {
    if (version !== loadVersion) return;
    total.value = 0;
    loadError.value = translate("节点加载失败: {0}", e.message);
  } finally {
    if (version === loadVersion) loading.value = false;
  }
}
function filter(target: "type" | "subscription", v: string) {
  page.value = 1;
  if (target === "type") typeFilter.value = v;
  else subscriptionID.value = v;
}
function toggle(id: number) {
  const n = new Set(selected.value);
  n.has(id) ? n.delete(id) : n.add(id);
  selected.value = n;
}
function toggleAll() {
  selected.value =
    selected.value.size === nodes.value.length
      ? new Set()
      : new Set(nodes.value.map((n) => n.id));
}
type NodeToggle = "enabled" | "preferred";
async function updateNode(
  { uid, id }: NodeItem,
  field: NodeToggle,
  value: boolean,
) {
  if (field === "enabled") await api.setNodeEnabled(uid, id, value);
  else await api.setNodePreferred(uid, id, value);
  ++toggleVersion;
  nodes.value.forEach((n) => {
    if (n.id === id) n[field] = value;
  });
  if (detail.value?.id === id) detail.value[field] = value;
}
async function enabled(n: NodeItem) {
  try {
    await updateNode(n, "enabled", !n.enabled);
  } catch (e: any) {
    show(translate("更新启用状态失败: {0}", e.message), "error");
  }
}
async function preferred(n: NodeItem) {
  try {
    await updateNode(n, "preferred", !n.preferred);
  } catch (e: any) {
    show(translate("更新首选状态失败: {0}", e.message), "error");
  }
}
async function batchToggle(field: NodeToggle, value: boolean) {
  const targets = selectedNodes.value;
  const results = await Promise.allSettled(
    targets.map((node) => updateNode(node, field, value)),
  );
  const failures = results.filter((result) => result.status === "rejected");
  if (failures.length) {
    show(
      translate(
        "批量更新节点失败（成功 {0}，失败 {1}）: {2}",
        targets.length - failures.length,
        failures.length,
        failures[0].reason.message,
      ),
      "error",
    );
  } else if (field === "preferred") {
    show(translate("已将 {0} 个节点标记为首选", targets.length));
  } else {
    show(
      translate(
        "已{0} {1} 个节点",
        value ? translate("启用") : translate("禁用"),
        targets.length,
      ),
    );
  }
}
async function ping(
  uids = (selectedNodes.value.length ? selectedNodes.value : nodes.value).map(
    (n) => n.uid,
  ),
) {
  const uniqueUIDs = [...new Set(uids)];
  if (!uniqueUIDs.length) return;
  tcpingLoading.value = true;
  tcping.value = new Set([...tcping.value, ...uniqueUIDs]);
  try {
    const r = await api.tcpingNodes(uniqueUIDs),
      m = new Map(r.map((x) => [x.uid, x]));
    nodes.value.forEach((n) => {
      const x = m.get(n.uid);
      if (x) {
        n.latency_ms = x.success ? x.latency_ms : 0;
        n.status = x.success ? "available" : "unavailable";
      }
    });
    show(
      translate(
        "TCPing 完成：{0}/{1} 个节点可连通",
        r.filter((x) => x.success).length,
        r.length,
      ),
    );
  } catch (e: any) {
    show(translate("TCPing 失败: {0}", e.message), "error");
  } finally {
    tcpingLoading.value = false;
    uniqueUIDs.forEach((x) => tcping.value.delete(x));
    tcping.value = new Set(tcping.value);
  }
}
async function emoji() {
  try {
    const r = await api.addNodeEmoji(selectedIDs.value);
    show(
      translate(
        "添加 emoji 完成：成功 {0}，失败/跳过 {1}",
        r.success,
        r.failed,
      ),
      r.failed ? "error" : "success",
    );
    await loadNodes();
  } catch (e: any) {
    show(translate("添加 emoji 失败: {0}", e.message), "error");
  }
}
function openRename() {
  renameText.value =
    renameMode.value === "lines"
      ? selectedNodes.value.map((n) => n.name).join("\n")
      : "";
  findText.value = "";
  replaceText.value = "";
  renameOpen.value = true;
}
async function saveRename() {
  try {
    const payload: NodeBatchRenameRequest = {
      ids: selectedIDs.value,
      mode: renameMode.value,
    };
    if (renameMode.value === "lines")
      payload.names = renameText.value.split("\n");
    else if (renameMode.value === "replace") {
      payload.find = findText.value;
      payload.replace = replaceText.value;
    } else payload[renameMode.value] = renameText.value;
    const r = await api.batchRenameNodes(payload);
    show(
      translate("修改名称完成：成功 {0}，失败 {1}", r.success, r.failed),
      r.failed ? "error" : "success",
    );
    renameOpen.value = false;
    await loadNodes();
  } catch (e: any) {
    show(translate("修改名称失败: {0}", e.message), "error");
  }
}
async function remove() {
  const target = deletion.value;
  if (!target?.ids.length || deleting.value) return;
  deleting.value = true;
  try {
    const r = await api.batchDeleteNodes(target.ids);
    show(
      translate("删除完成：成功 {0}，失败 {1}", r.success, r.failed),
      r.failed ? "error" : "success",
    );
    deletion.value = null;
    await Promise.all([loadNodes(), loadFacets()]);
  } catch (e: any) {
    show(translate("删除失败: {0}", e.message), "error");
  } finally {
    deleting.value = false;
  }
}
const manualSource = computed(
  () => subscriptions.value.find((s) => s.url === "manual://local")?.id,
);
function subscriptionLabel(id: number, name: string) {
  return id === manualSource.value ? translate("手动导入") : name || String(id);
}
function toggleLabel(enabled: boolean) {
  if (!english.value) return enabled ? "禁用" : "启用";
  return enabled ? translate("禁用节点") : translate("启用节点");
}
function nodeStatus(status: string) {
  switch (status) {
    case "available":
      return translate("可用");
    case "unavailable":
      return translate("不可用");
    case "unknown":
      return translate("未知");
    default:
      return status;
  }
}
function address({ server, server_port }: NodeItem) {
  if (!server || /[\s/@?#]/.test(server)) return "—";
  if (!server_port) return server;
  const host =
    server.includes(":") && !server.startsWith("[") ? `[${server}]` : server;
  return `${host}:${server_port}`;
}
const formatUpdatedAt = (value: number) =>
    value > 0
      ? new Date(value).toLocaleString(displayLocale.value, {
          hourCycle: "h23",
        })
      : "--",
  pretty = (s: string) => {
    try {
      return JSON.stringify(JSON.parse(s || "{}"), null, 2);
    } catch {
      return s || "{}";
    }
  };
async function shareNode(node: NodeItem) {
  if (sharingNode.value !== null) return;
  sharingNode.value = node.id;
  try {
    const result = await api.getNodeShare(node.id);
    await writeClipboardText(result.uri);
    show(translate("{0} 节点分享链接已复制", node.type.toUpperCase()));
  } catch (e: any) {
    show(translate("节点分享失败: {0}", e.message), "error");
  } finally {
    sharingNode.value = null;
  }
}
function openBatchShare() {
  shareTargets.value = selectedNodes.value.map(({ id, name }) => ({
    id,
    name,
  }));
}
watch(
  [
    keyword,
    subscriptionID,
    typeFilter,
    statusFilter,
    enabledFilter,
    preferredFilter,
    page,
    pageSize,
  ],
  loadNodes,
);
onMounted(async () => {
  void loadFacets();
  void loadNodes();
  try {
    subscriptions.value = await api.getSubscriptions();
  } catch (e: any) {
    show(translate("订阅加载失败: {0}", e.message), "error");
  }
});
</script>
<template>
  <div class="space-y-4">
    <PageHeader :title="translate('节点管理')" />
    <div
      class="aw-nodes-tabs flex gap-1 overflow-x-auto sm:gap-2 border-b border-[var(--border-default)]"
      role="tablist"
      :aria-label="translate('节点管理')"
    >
      <button
        v-for="tab in [
          { value: 'nodes' as const, label: translate('节点列表'), icon: List },
          {
            value: 'node-groups' as const,
            label: translate('节点分组'),
            icon: Layers,
          },
          {
            value: 'policy' as const,
            label: translate('策略面板'),
            icon: FolderKanban,
          },
        ]"
        :id="`nodes-tab-${tab.value}`"
        :key="tab.value"
        role="tab"
        :aria-selected="activeTab === tab.value"
        :aria-controls="`nodes-panel-${tab.value}`"
        class="inline-flex shrink-0 items-center gap-1.5 whitespace-nowrap px-2.5 py-2 text-[var(--text-secondary)] sm:gap-2 sm:px-4"
        :class="
          activeTab === tab.value
            ? 'border-b-2 border-[var(--color-primary)] text-[var(--text-primary)]'
            : ''
        "
        @click="selectTab(tab.value)"
      >
        <component :is="tab.icon" :size="16" />{{ tab.label }}
      </button>
      <GlassSelection :active="activeTab" />
    </div>
    <Toast :message="message" :type="toastType" @dismiss="message = ''" />
    <section
      v-spotlight
      v-show="activeTab === 'nodes'"
      id="nodes-panel-nodes"
      role="tabpanel"
      aria-labelledby="nodes-tab-nodes"
      class="rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)]"
      :class="isNarrowViewport ? 'p-3' : 'p-5'"
    >
      <div
        ref="headerRow"
        class="relative flex items-center justify-between gap-3"
        :class="isNarrowViewport ? 'mb-2' : 'mb-4'"
      >
        <div
          ref="summaryGroup"
          class="min-w-0 max-w-[calc(100%-2.75rem)] shrink-0"
        >
          <div class="w-max max-w-full">
            <h2 class="font-semibold text-[var(--text-primary)]">
              {{ translate("节点列表 ({0})", total) }}
            </h2>
            <p class="text-xs text-[var(--text-secondary)]">
              {{
                translate("管理订阅解析后的节点，控制是否参与后续配置生成。")
              }}
            </p>
          </div>
        </div>
        <button
          v-if="actionsCollapsed"
          class="aw-action-button w-8 !px-0"
          :aria-expanded="actionsOpen"
          aria-controls="node-actions"
          :aria-label="
            actionsOpen ? translate('收起节点操作') : translate('展开节点操作')
          "
          :title="
            actionsOpen ? translate('收起节点操作') : translate('展开节点操作')
          "
          @click="actionsOpen = !actionsOpen"
        >
          <ChevronDown v-if="actionsOpen" :size="16" />
          <MoreHorizontal v-else :size="16" />
        </button>
        <div
          ref="actionsRow"
          id="node-actions"
          class="gap-2 [&>button]:shrink-0"
          :class="
            actionsCollapsed
              ? actionsOpen
                ? 'absolute right-0 top-full z-20 mt-2 flex max-h-[70vh] w-max max-w-full flex-col items-stretch overflow-y-auto rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-elevated)] p-2 shadow-[var(--shadow-card)] [&>button]:justify-start'
                : 'invisible pointer-events-none absolute inset-x-0 top-0 flex h-0 w-full flex-wrap overflow-hidden'
              : 'flex flex-nowrap'
          "
          :inert="actionsCollapsed && !actionsOpen"
          :aria-hidden="actionsCollapsed && !actionsOpen ? true : undefined"
          role="group"
          :aria-label="translate('节点操作')"
          @click="chooseAction"
        >
          <button
            class="aw-action-button aw-action-neutral"
            :disabled="tcpingLoading || !nodes.length"
            @click="ping()"
          >
            <Zap :size="14" />{{ translate("节点测速") }}</button
          ><button
            class="aw-action-button aw-action-neutral"
            @click="
              api
                .syncAllSubscriptions()
                .then(() => show(translate('已触发外部订阅同步')))
            "
          >
            <RefreshCw :size="14" />{{ translate("同步外部订阅") }}</button
          ><button
            class="aw-action-button aw-action-neutral"
            :disabled="!selectedNodes.length"
            @click="openBatchShare"
          >
            <Share2 :size="14" />{{ translate("批量分享") }}</button
          ><button
            class="aw-action-button aw-action-neutral"
            :disabled="!selectedNodes.length"
            @click="emoji"
          >
            <Smile :size="14" />{{ translate("添加 emoji") }}</button
          ><button
            class="aw-action-button aw-action-neutral"
            :disabled="!selectedNodes.length"
            @click="openRename"
          >
            <Edit3 :size="14" />{{ translate("修改名称") }}</button
          ><button
            class="aw-action-button aw-action-neutral"
            :disabled="!selectedNodes.length"
            @click="batchToggle('preferred', true)"
          >
            <Tags :size="14" />{{ translate("管理首选") }}</button
          ><button
            class="aw-action-button aw-action-neutral"
            :disabled="!selectedNodes.length"
            @click="batchToggle('enabled', false)"
          >
            <PowerOff :size="14" />{{ translate("批量禁用") }}</button
          ><button
            class="aw-action-button aw-action-danger"
            :disabled="!selectedNodes.length"
            @click="deletion = { ids: selectedIDs }"
          >
            <Trash2 :size="14" />{{ translate("批量删除") }}</button
          ><button
            class="aw-action-button aw-action-success"
            :disabled="!selectedNodes.length"
            @click="batchToggle('enabled', true)"
          >
            <Power :size="14" />{{ translate("批量启用") }}
          </button>
        </div>
      </div>
      <div v-if="isNarrowViewport" class="mb-2 flex items-center gap-1.5">
        <input
          v-model="keyword"
          :placeholder="translate('搜索名称 / 地址 / UID')"
          :aria-label="translate('搜索名称 / 地址 / UID')"
          class="aw-input !h-[34px] !min-h-0 min-w-0 flex-1 !text-sm"
        />
        <button
          class="aw-action-button !h-[34px] !min-h-0 min-w-[34px] !px-2"
          :class="{ 'text-[var(--color-primary)]': filtersOpen || filterCount }"
          aria-controls="node-facets node-filters"
          :aria-expanded="filtersOpen"
          :aria-label="translate('节点筛选')"
          @click="filtersOpen = !filtersOpen"
        >
          <SlidersHorizontal :size="16" />
          <span v-if="filterCount">{{ filterCount }}</span>
        </button>
      </div>
      <div
        id="node-facets"
        v-show="!isNarrowViewport || filtersOpen"
        class="mb-4 space-y-3 rounded-md border border-[var(--border-default)] bg-[var(--bg-base)] p-3"
      >
        <div
          v-for="set in [
            {
              label: translate('按协议筛选'),
              items: typeFacets,
              current: typeFilter,
              target: 'type' as const,
            },
            {
              label: translate('按订阅筛选'),
              items: subscriptionFacets,
              current: subscriptionID,
              target: 'subscription' as const,
            },
          ]"
          :key="set.label"
        >
          <div class="mb-2 text-xs text-[var(--text-tertiary)]">
            {{ set.label }}
          </div>
          <div class="flex flex-wrap gap-2">
            <button
              :class="['aw-filter-chip', !set.current && 'active']"
              @click="filter(set.target, '')"
            >
              {{ translate("全部 ({0})", facetsTotal) }}</button
            ><button
              v-for="x in set.items"
              :key="x.value"
              :class="['aw-filter-chip', set.current === x.value && 'active']"
              @click="filter(set.target, x.value)"
            >
              {{
                set.target === "subscription"
                  ? subscriptionLabel(Number(x.value), x.label)
                  : x.label
              }}
              ({{ x.count }})
            </button>
          </div>
        </div>
      </div>
      <div
        id="node-filters"
        v-show="!isNarrowViewport || filtersOpen"
        class="mb-4 grid gap-3 md:grid-cols-2"
        :class="
          english
            ? 'xl:grid-cols-[minmax(0,2fr)_minmax(150px,1fr)_repeat(4,minmax(0,1fr))] [&_select]:!pr-2'
            : 'xl:grid-cols-6'
        "
      >
        <input
          v-if="!isNarrowViewport"
          v-model="keyword"
          :placeholder="translate('搜索名称 / 地址 / UID')"
          :aria-label="translate('搜索名称 / 地址 / UID')"
          class="aw-input"
          :class="{ 'xl:col-span-2': !english }"
        /><select
          v-model="subscriptionID"
          class="aw-input"
          :aria-label="translate('订阅来源')"
        >
          <option value="">{{ translate("全部订阅") }}</option>
          <option v-for="s in subscriptions" :key="s.id" :value="s.id">
            {{ subscriptionLabel(s.id, s.name) }}
          </option></select
        ><select
          v-model="typeFilter"
          class="aw-input"
          :aria-label="translate('协议类型')"
        >
          <option value="">{{ translate("全部协议") }}</option>
          <option v-for="x in typeFacets" :key="x.value" :value="x.value">
            {{ x.label }}
          </option></select
        ><select
          v-model="statusFilter"
          class="aw-input"
          :aria-label="translate('节点状态')"
        >
          <option value="">{{ translate("全部状态") }}</option>
          <option value="unknown">{{ translate("未知") }}</option>
          <option value="available">{{ translate("可用") }}</option>
          <option value="unavailable">{{ translate("不可用") }}</option>
        </select>
        <div
          :class="
            english ? 'contents' : 'grid grid-cols-2 gap-2 [&>select]:!px-1'
          "
        >
          <select
            v-model="enabledFilter"
            class="aw-input"
            :aria-label="translate('启用状态')"
          >
            <option value="">{{ translate("启用状态") }}</option>
            <option value="true">{{ translate("已启用") }}</option>
            <option value="false">{{ translate("已禁用") }}</option></select
          ><select
            v-model="preferredFilter"
            class="aw-input"
            :aria-label="translate('首选状态')"
          >
            <option value="">{{ translate("首选状态") }}</option>
            <option value="true">{{ translate("首选") }}</option>
            <option value="false">{{ translate("非首选") }}</option>
          </select>
        </div>
      </div>
      <label
        v-if="!isNarrowViewport && !loadError"
        class="mb-3 flex items-center gap-2 text-xs sm:hidden"
      >
        <input
          type="checkbox"
          :checked="nodes.length > 0 && selected.size === nodes.length"
          @change="toggleAll"
        />{{ translate("选择当前页") }}
      </label>
      <div
        v-if="loadError"
        role="alert"
        class="flex flex-wrap items-center justify-center gap-2 py-8 text-sm"
      >
        <span class="text-[var(--color-error)] [overflow-wrap:anywhere]">{{
          loadError
        }}</span>
        <button class="aw-action-button aw-action-neutral" @click="loadNodes">
          {{ translate("重试") }}
        </button>
      </div>
      <MobileNodeTable
        v-else-if="isNarrowViewport"
        v-slot="{ node }"
        :nodes="nodes"
        :flags="flags"
        :loading="loading"
        :selected="selected"
        :tcping="tcping"
        :subscription-label="subscriptionLabel"
        @toggle="toggle"
        @toggle-all="toggleAll"
        @ping="ping([$event])"
        @preferred="preferred"
      >
        <div class="space-y-1 px-2 py-3 [overflow-wrap:anywhere]">
          <div class="font-semibold text-[var(--text-primary)]">
            {{ node.name }}
          </div>
          <div>
            {{ node.type }} · {{ address(node) }} ·
            {{ nodeStatus(node.status) }}
          </div>
          <div>
            {{
              translate(
                "订阅：{0}",
                subscriptionLabel(node.subscription_id, node.subscription_name),
              )
            }}
          </div>
          <div>
            {{ translate("更新时间") }} · {{ formatUpdatedAt(node.updated_at) }}
          </div>
          <div
            class="flex flex-wrap gap-1.5 pt-1 [&>button]:grow [&>button]:basis-[28%]"
          >
            <button
              class="aw-action-button"
              :class="node.enabled ? 'aw-action-neutral' : 'aw-action-success'"
              @click="enabled(node)"
            >
              <PowerOff v-if="node.enabled" :size="14" /><Power
                v-else
                :size="14"
              />{{ toggleLabel(node.enabled) }}
            </button>
            <button
              class="aw-action-button aw-action-neutral"
              @click="traceNode = node"
            >
              <RouteIcon :size="14" />{{ translate("路由追踪") }}
            </button>
            <button
              class="aw-action-button aw-action-neutral"
              @click="exitIPNode = node"
            >
              <Globe2 :size="14" />{{ translate("出口 IP") }}
            </button>
            <button
              class="aw-action-button aw-action-neutral"
              @click="detail = node"
            >
              <Eye :size="14" />{{ translate("详情") }}
            </button>
            <button
              class="aw-action-button aw-action-danger"
              @click="deletion = { ids: [node.id], name: node.name }"
            >
              <Trash2 :size="14" />{{ translate("删除") }}
            </button>
          </div>
        </div>
      </MobileNodeTable>
      <div v-else class="aw-data-table-wrap aw-mobile-table-wrap @container">
        <table
          class="aw-data-table aw-mobile-table table-fixed"
          :class="
            english
              ? 'min-w-[1018px] [&_td]:!px-1.5 [&_th]:!px-1.5'
              : 'min-w-[1392px]'
          "
        >
          <colgroup>
            <col :class="english ? 'w-[30px]' : 'w-10'" />
            <col :class="english ? 'w-[146px]' : 'w-48'" />
            <col :class="english ? 'w-[66px]' : 'w-20'" />
            <col :class="english ? 'w-[124px] @min-[1184px]:w-36' : 'w-56'" />
            <col class="w-24" />
            <col :class="english ? 'w-20' : 'w-24'" />
            <col :class="english ? 'w-[84px]' : 'w-[88px]'" />
            <col :class="english ? 'w-[82px]' : 'w-20'" />
            <col
              :class="english ? 'w-[82px] @min-[1184px]:w-[134px]' : 'w-36'"
            />
            <col
              :class="
                english ? 'w-[228px] @min-[1184px]:w-[308px]' : 'w-[352px]'
              "
            />
          </colgroup>
          <thead>
            <tr>
              <th>
                <input
                  type="checkbox"
                  :checked="nodes.length > 0 && selected.size === nodes.length"
                  @change="toggleAll"
                />
              </th>
              <th
                v-for="c in [
                  translate('名称'),
                  translate('协议'),
                  translate('地址'),
                  translate('订阅'),
                  translate('延迟'),
                  translate('状态'),
                  translate('启用'),
                  translate('更新时间'),
                  translate('操作'),
                ]"
                :key="c"
                :class="
                  c === translate('操作')
                    ? 'sticky right-0 z-20 bg-[var(--bg-inset)]'
                    : ''
                "
              >
                {{ c }}
              </th>
            </tr>
          </thead>
          <tbody>
            <tr v-if="!nodes.length">
              <td colspan="10" class="py-14 text-center">
                {{
                  loading
                    ? translate("加载中...")
                    : translate("暂无节点，请先同步订阅。")
                }}
              </td>
            </tr>
            <tr
              v-for="n in nodes"
              v-else
              :key="n.id"
              :data-selected="selected.has(n.id)"
            >
              <td class="aw-mobile-selection">
                <input
                  type="checkbox"
                  :checked="selected.has(n.id)"
                  :aria-label="translate('选择 {0}', n.name)"
                  @change="toggle(n.id)"
                />
              </td>
              <td class="aw-mobile-title truncate" :title="n.name">
                <NodeFlagName :name="n.name" :flag="flags[n.id]" />
              </td>
              <td
                :data-label="translate('协议')"
                class="truncate"
                :title="n.type"
              >
                {{ n.type }}
              </td>
              <td
                :data-label="translate('地址')"
                class="truncate"
                :title="address(n)"
              >
                {{ address(n) }}
              </td>
              <td
                :data-label="translate('订阅')"
                class="truncate"
                :title="
                  subscriptionLabel(n.subscription_id, n.subscription_name)
                "
              >
                {{ subscriptionLabel(n.subscription_id, n.subscription_name) }}
              </td>
              <td :data-label="translate('延迟')" class="whitespace-nowrap">
                <button @click="ping([n.uid])">
                  {{
                    tcping.has(n.uid)
                      ? translate("测速中…")
                      : n.latency_ms > 0
                        ? `${n.latency_ms} ms`
                        : "--"
                  }}
                </button>
              </td>
              <td
                :data-label="translate('状态')"
                class="truncate"
                :title="nodeStatus(n.status)"
              >
                {{ nodeStatus(n.status) }}
              </td>
              <td :data-label="translate('启用')">
                <button @click="enabled(n)">
                  {{ n.enabled ? translate("启用") : translate("禁用") }}
                </button>
              </td>
              <td
                :data-label="translate('更新时间')"
                :class="english ? 'whitespace-normal' : 'truncate'"
                :title="formatUpdatedAt(n.updated_at)"
              >
                {{ formatUpdatedAt(n.updated_at) }}
              </td>
              <td
                class="aw-mobile-actions sticky right-0 z-[1] whitespace-nowrap bg-[var(--bg-surface)]"
              >
                <div
                  class="flex items-center gap-1.5"
                  :class="{
                    '[&>button]:!px-1 @max-[1184px]:[&_svg]:hidden': english,
                  }"
                >
                  <button
                    class="aw-action-button aw-action-neutral"
                    :title="translate('追踪到节点服务器的网络路由')"
                    @click="traceNode = n"
                  >
                    <RouteIcon :size="13" />{{ translate("路由追踪") }}
                  </button>
                  <button
                    class="aw-action-button aw-action-neutral"
                    :title="translate('通过当前节点查询出口 IP')"
                    @click="exitIPNode = n"
                  >
                    <Globe2 :size="13" />{{ translate("出口 IP") }}
                  </button>
                  <button
                    class="aw-action-button aw-action-neutral"
                    @click="detail = n"
                  >
                    <Eye :size="13" />{{ translate("详情") }}
                  </button>
                  <button
                    class="aw-action-button aw-action-danger"
                    @click="deletion = { ids: [n.id], name: n.name }"
                  >
                    <Trash2 :size="13" />{{ translate("删除") }}
                  </button>
                </div>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <Pagination
        v-if="!loadError"
        :total="total"
        :page="page"
        :page-size="pageSize"
        :total-pages="totalPages"
        @page-change="page = $event"
        @page-size-change="
          pageSize = $event;
          page = 1;
        "
      />
    </section>
    <div
      v-if="activeTab === 'node-groups'"
      id="nodes-panel-node-groups"
      role="tabpanel"
      aria-labelledby="nodes-tab-node-groups"
    >
      <NodeGroupsPanel />
    </div>
    <div
      v-if="activeTab === 'policy'"
      id="nodes-panel-policy"
      role="tabpanel"
      aria-labelledby="nodes-tab-policy"
    >
      <NodePolicyPanel @notify="show" />
    </div>
    <NodeBatchShareModal
      v-if="shareTargets.length"
      :nodes="shareTargets"
      @close="shareTargets = []"
    />
    <Modal
      :open="!!detail"
      :title="translate('节点详情')"
      size="lg"
      @close="detail = null"
      ><template #actions>
        <button
          v-if="detail"
          class="aw-action-button aw-action-neutral"
          :disabled="sharingNode === detail.id"
          @click="shareNode(detail)"
        >
          <Share2 :size="13" />{{
            sharingNode === detail.id
              ? translate("生成中...")
              : translate("分享链接")
          }}
        </button>
      </template>
      <template v-if="detail"
        ><div class="grid gap-3 [overflow-wrap:anywhere] md:grid-cols-2">
          <div class="md:col-span-2">
            {{ translate("名称：") }}
            <NodeFlagName :name="detail.name" :flag="flags[detail.id]" />
          </div>
          <div>{{ translate("UID：{0}", detail.uid) }}</div>
          <div>{{ translate("地址：{0}", address(detail)) }}</div>
          <div>{{ translate("协议：{0}", detail.type) }}</div>
          <div>
            {{
              translate(
                "订阅：{0}",
                subscriptionLabel(
                  detail.subscription_id,
                  detail.subscription_name,
                ),
              )
            }}
          </div>
          <button
            class="aw-action-button aw-action-neutral justify-self-start"
            :aria-pressed="detail.preferred"
            @click="preferred(detail)"
          >
            <Star
              :size="13"
              :fill="detail.preferred ? 'currentColor' : 'none'"
            />
            {{
              detail.preferred ? translate("取消首选") : translate("设为首选")
            }}
          </button>
        </div>
        <pre
          class="mt-4 max-h-[50vh] overflow-auto rounded-md bg-[var(--bg-base)] p-4 text-xs"
          >{{ pretty(detail.raw_json) }}</pre>
      </template></Modal
    >
    <NodeTracerouteModal
      :node="traceNode"
      :flag="traceNode ? flags[traceNode.id] : ''"
      @close="traceNode = null"
    />
    <NodeExitIPModal
      :node="exitIPNode"
      :flag="exitIPNode ? flags[exitIPNode.id] : ''"
      @close="exitIPNode = null"
    />
    <Modal
      :open="renameOpen"
      :title="translate('批量修改名称 ({0})', selectedNodes.length)"
      @close="renameOpen = false"
      ><select
        v-model="renameMode"
        class="aw-input w-full"
        :aria-label="translate('重命名方式')"
      >
        <option value="prefix">{{ translate("添加前缀") }}</option>
        <option value="suffix">{{ translate("添加后缀") }}</option>
        <option value="replace">{{ translate("查找替换") }}</option>
        <option value="lines">{{ translate("按行改名") }}</option>
      </select>
      <div
        v-if="renameMode === 'replace'"
        class="mt-3 grid gap-3 md:grid-cols-2"
      >
        <input
          v-model="findText"
          class="aw-input"
          :placeholder="translate('查找文本')"
        /><input
          v-model="replaceText"
          class="aw-input"
          :placeholder="translate('替换为')"
        />
      </div>
      <textarea
        v-else-if="renameMode === 'lines'"
        v-model="renameText"
        rows="8"
        class="aw-input mt-3 w-full"
      /><input
        v-else
        v-model="renameText"
        class="aw-input mt-3 w-full"
      /><template #footer
        ><button class="aw-action-button" @click="renameOpen = false">
          {{ translate("取消") }}</button
        ><button class="aw-action-button" @click="saveRename">
          {{ translate("保存") }}
        </button></template
      ></Modal
    >
    <ConfirmDialog
      :open="!!deletion"
      :title="
        deletion?.name != null
          ? translate('确认删除')
          : translate('批量删除节点')
      "
      :message="
        deletion?.name != null
          ? translate('确定删除“{0}”吗？', deletion.name)
          : translate(
              '确定删除选中的 {0} 个节点吗？此操作不可恢复。',
              deletion?.ids.length ?? 0,
            )
      "
      danger
      :confirm-text="translate('删除')"
      @confirm="remove"
      @cancel="!deleting && (deletion = null)"
    />
  </div>
</template>
