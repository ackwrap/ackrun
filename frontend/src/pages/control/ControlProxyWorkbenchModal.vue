<script setup lang="ts">
import GlassSelection from "@/components/ui/GlassSelection.vue";
import { translate } from "@/services/i18n";
import {
  computed,
  nextTick,
  onBeforeUnmount,
  onMounted,
  reactive,
  ref,
  shallowReactive,
  watch,
} from "vue";
import {
  ArrowDownUp,
  ChevronsDownUp,
  ChevronsUpDown,
  FolderKanban,
  Layers,
  Loader2,
  Server,
  Zap,
} from "lucide-vue-next";
import Modal from "@/components/ui/Modal.vue";
import {
  getClashClient,
  type ProxyGroup,
  type ProxyMap,
} from "@/services/clash";
import {
  classifyProxyGroup,
  latestProxyDelay,
  resolveProxyName,
  type ProxyGroupCategory,
} from "@/utils/controlActivity";
import ControlProxyGroupCard from "./ControlProxyGroupCard.vue";

const props = defineProps<{
  open: boolean;
  initialGroup?: string;
  isRunning: boolean;
  proxies: ProxyMap | null;
  proxyRates: Record<string, number>;
  groups: ProxyGroup[];
}>();

const emit = defineEmits<{
  close: [];
  refresh: [];
  notify: [message: string, type: "success" | "error" | "info"];
}>();

type CategoryTab = "all" | ProxyGroupCategory;
type GroupProbeOutcome = "completed" | "failed" | "canceled";

const activeTab = ref<CategoryTab>("all");
const search = ref("");
const sortByDelay = ref(false);
const expandedGroups = ref<Record<string, boolean>>({});
const groupProbes = shallowReactive(
  new Map<string, Promise<GroupProbeOutcome>>(),
);
const testingNodes = reactive(new Set<string>());
const testingAll = ref(false);
const savingNode = ref("");
const actionError = ref("");
const workbenchContainer = ref<HTMLElement | null>(null);
const probeControllers = new Set<AbortController>();
let probeRevision = 0;

const desktopLayout = window.matchMedia("(min-width: 48rem)");
const twoColumns = ref(desktopLayout.matches);

function updateLayout(event: MediaQueryListEvent) {
  twoColumns.value = event.matches;
}

const proxyMap = computed<ProxyMap>(() => props.proxies || {});

const categorized = computed(() =>
  props.groups.map((group) => ({
    group,
    category: classifyProxyGroup(group, proxyMap.value),
  })),
);

const tabCounts = computed(() => {
  let policy = 0;
  let nodeGroup = 0;
  for (const item of categorized.value) {
    if (item.category === "policy") policy += 1;
    else nodeGroup += 1;
  }
  return {
    all: categorized.value.length,
    policy,
    node_group: nodeGroup,
  };
});

const tabs = computed(() => [
  {
    id: "all" as const,
    label: translate("全部"),
    count: tabCounts.value.all,
    icon: Layers,
  },
  {
    id: "policy" as const,
    label: translate("策略组"),
    count: tabCounts.value.policy,
    icon: FolderKanban,
  },
  {
    id: "node_group" as const,
    label: translate("节点组"),
    count: tabCounts.value.node_group,
    icon: Server,
  },
]);

const filteredGroups = computed(() => {
  const keyword = search.value.trim().toLowerCase();
  const base = categorized.value
    .filter(
      (item) => activeTab.value === "all" || item.category === activeTab.value,
    )
    .filter(({ group }) => {
      if (!keyword) return true;
      if (group.name.toLowerCase().includes(keyword)) return true;
      return group.all.some((memberName) => {
        const resolved = resolveProxyName(memberName, proxyMap.value);
        return (
          memberName.toLowerCase().includes(keyword) ||
          resolved.toLowerCase().includes(keyword)
        );
      });
    })
    .map((item) => item.group);

  if (!sortByDelay.value) return base;
  return [...base].sort((a, b) => {
    const delayA = latestProxyDelay(a.name, proxyMap.value);
    const delayB = latestProxyDelay(b.name, proxyMap.value);
    if (delayA === null && delayB === null) return 0;
    if (delayA === null) return 1;
    if (delayB === null) return -1;
    return delayA - delayB;
  });
});

const leftColumnGroups = computed(() =>
  filteredGroups.value.filter((_, index) => index % 2 === 0),
);
const rightColumnGroups = computed(() =>
  filteredGroups.value.filter((_, index) => index % 2 === 1),
);

const allExpanded = computed(
  () =>
    filteredGroups.value.length > 0 &&
    filteredGroups.value.every((group) => isGroupExpanded(group)),
);

function isGroupExpanded(group: ProxyGroup): boolean {
  if (expandedGroups.value[group.name] !== undefined) {
    return expandedGroups.value[group.name];
  }
  const keyword = search.value.trim().toLowerCase();
  if (keyword && !group.name.toLowerCase().includes(keyword)) {
    return true;
  }
  return false;
}

function toggleGroup(name: string) {
  const group = props.groups.find((item) => item.name === name);
  const currentlyExpanded = group
    ? isGroupExpanded(group)
    : Boolean(expandedGroups.value[name]);
  expandedGroups.value = {
    ...expandedGroups.value,
    [name]: !currentlyExpanded,
  };
}

function toggleAllExpanded() {
  const nextValue = !allExpanded.value;
  const next = { ...expandedGroups.value };
  for (const group of filteredGroups.value) {
    next[group.name] = nextValue;
  }
  expandedGroups.value = next;
}

function abortActiveProbes() {
  probeRevision++;
  for (const controller of probeControllers) {
    controller.abort();
  }
  probeControllers.clear();
  groupProbes.clear();
  testingNodes.clear();
  testingAll.value = false;
}

async function selectNode(groupName: string, memberName: string) {
  const group = props.groups.find((item) => item.name === groupName);
  if (!group || group.type.toLowerCase() !== "selector") return;
  if (!props.isRunning || savingNode.value || group.now === memberName) return;

  savingNode.value = memberName;
  actionError.value = "";
  try {
    await getClashClient().selectProxy(groupName, memberName);
    emit("notify", translate("{0} 已切换节点", groupName), "success");
    emit("refresh");
  } catch (error: any) {
    actionError.value = translate("切换失败: {0}", error.message);
  } finally {
    savingNode.value = "";
  }
}

async function testSingleNode(memberName: string) {
  if (!props.open || !props.isRunning || testingNodes.has(memberName)) return;
  const controller = new AbortController();
  probeControllers.add(controller);
  testingNodes.add(memberName);
  actionError.value = "";
  try {
    const result = await getClashClient().testProxyDelay(memberName, {
      timeout: 5000,
      signal: controller.signal,
    });
    if (controller.signal.aborted) return;
    emit(
      "notify",
      translate("{0} 延迟 {1} ms", memberName, result.delay),
      "success",
    );
    emit("refresh");
  } catch (error: any) {
    if (!controller.signal.aborted) {
      emit(
        "notify",
        translate("{0} 测速失败: {1}", memberName, error.message),
        "error",
      );
      emit("refresh");
    }
  } finally {
    if (probeControllers.delete(controller)) testingNodes.delete(memberName);
  }
}

async function testSingleGroup(
  groupName: string,
  quiet = false,
): Promise<GroupProbeOutcome> {
  if (!props.open || !props.isRunning) return "canceled";
  const active = groupProbes.get(groupName);
  if (active) return active;

  const controller = new AbortController();
  probeControllers.add(controller);
  if (!quiet) actionError.value = "";
  const probe = runGroupProbe(groupName, controller, quiet);
  groupProbes.set(groupName, probe);
  return probe;
}

async function runGroupProbe(
  groupName: string,
  controller: AbortController,
  quiet: boolean,
): Promise<GroupProbeOutcome> {
  try {
    const result = await getClashClient().testGroupDelay(groupName, {
      timeout: 6000,
      signal: controller.signal,
    });
    if (controller.signal.aborted) return "canceled";
    const reachable = Object.keys(result || {}).length;
    if (!quiet) {
      emit(
        "notify",
        translate("{0} 测速完成，{1} 个节点可用", groupName, reachable),
        reachable > 0 ? "success" : "info",
      );
    }
    emit("refresh");
    return "completed";
  } catch (error: any) {
    if (controller.signal.aborted) return "canceled";
    if (!quiet) {
      actionError.value = translate(
        "{0} 测速失败: {1}",
        groupName,
        error.message,
      );
    }
    return "failed";
  } finally {
    if (probeControllers.delete(controller)) groupProbes.delete(groupName);
  }
}

async function testVisibleGroups() {
  if (
    !props.open ||
    !props.isRunning ||
    testingAll.value ||
    !filteredGroups.value.length
  )
    return;
  testingAll.value = true;
  actionError.value = "";
  const revision = probeRevision;
  const targets = filteredGroups.value.map((item) => item.name);
  let completed = 0;
  let failed = 0;
  try {
    for (const groupName of targets) {
      if (revision !== probeRevision) return;
      const outcome = await testSingleGroup(groupName, true);
      if (outcome === "canceled") return;
      if (outcome === "completed") completed++;
      else failed++;
    }
    if (revision === probeRevision && props.open && props.isRunning) {
      emit(
        "notify",
        translate("策略组测速：{0} 组完成，{1} 组请求失败", completed, failed),
        failed ? "error" : "success",
      );
    }
  } finally {
    if (revision === probeRevision) testingAll.value = false;
  }
}

watch(
  () => [props.open, props.initialGroup] as const,
  async ([opened, initialGroup]) => {
    if (!opened) {
      abortActiveProbes();
      return;
    }
    actionError.value = "";
    activeTab.value = "all";
    search.value = "";
    if (initialGroup) {
      expandedGroups.value = { [initialGroup]: true };
      await nextTick();
      const target = workbenchContainer.value?.querySelector<HTMLElement>(
        `[data-group-name="${CSS.escape(initialGroup)}"]`,
      );
      target?.scrollIntoView({ behavior: "smooth", block: "nearest" });
    } else {
      expandedGroups.value = {};
    }
  },
);

watch(
  () => props.isRunning,
  (running) => {
    if (!running && props.open) {
      abortActiveProbes();
      emit("close");
    }
  },
);

onMounted(() => desktopLayout.addEventListener("change", updateLayout));
onBeforeUnmount(() => {
  desktopLayout.removeEventListener("change", updateLayout);
  abortActiveProbes();
});
</script>

<template>
  <Modal
    :open="open"
    :title="translate('策略组')"
    :width="1260"
    :closable="!savingNode"
    :close-on-backdrop="!savingNode"
    @close="emit('close')"
  >
    <template #title>
      <span class="flex items-center gap-2">
        <Layers :size="18" class="text-[var(--color-primary)]" />
        <span>{{ translate("策略组") }}</span>
        <span
          class="rounded-full bg-[var(--bg-inset)] px-2 py-0.5 text-xs font-medium tabular-nums text-[var(--text-secondary)]"
        >
          {{ groups.length }}
        </span>
      </span>
    </template>

    <div
      ref="workbenchContainer"
      class="aw-proxy-workbench -mt-3.5 space-y-3 sm:-mt-4"
    >
      <div
        class="aw-proxy-toolbar sticky top-0 z-10 -mx-4 border-b border-[var(--border-light)] bg-[var(--bg-elevated)] px-4 py-3 sm:-mx-6 sm:px-6"
      >
        <div
          class="flex flex-col gap-2.5 lg:flex-row lg:items-center lg:justify-between"
        >
          <div class="flex flex-wrap items-center gap-2">
            <div
              class="aw-segmented inline-flex flex-wrap gap-1 rounded-[var(--radius-lg)] bg-[var(--bg-inset)] p-1"
              role="tablist"
              :aria-label="translate('策略组分类')"
            >
              <button
                v-for="tab in tabs"
                :key="tab.id"
                type="button"
                role="tab"
                :aria-selected="activeTab === tab.id"
                class="focus-ring inline-flex h-8 items-center gap-1.5 rounded-[var(--radius-md)] px-3 text-xs font-medium transition-colors"
                :class="
                  activeTab === tab.id
                    ? 'bg-[var(--bg-surface)] text-[var(--text-primary)] shadow-[var(--shadow-thumb)]'
                    : 'text-[var(--text-secondary)] hover:text-[var(--text-primary)]'
                "
                @click="activeTab = tab.id"
              >
                <component :is="tab.icon" :size="14" />
                <span>{{ tab.label }}</span>
                <span
                  class="rounded-full bg-[var(--bg-inset)] px-1.5 py-0.5 text-[11px] tabular-nums text-[var(--text-tertiary)]"
                >
                  {{ tab.count }}
                </span>
              </button>
              <GlassSelection :active="activeTab" />
            </div>

            <input
              v-model="search"
              type="search"
              class="h-9 w-full min-w-0 sm:w-60"
              :placeholder="translate('搜索策略组或节点')"
              :aria-label="translate('搜索策略组或节点')"
            />
          </div>

          <div class="flex flex-wrap items-center gap-2">
            <button
              type="button"
              class="aw-action-button focus-ring inline-flex h-8 items-center gap-1.5 px-3 text-xs"
              :class="{
                'border-[var(--color-primary)] text-[var(--color-primary)]':
                  sortByDelay,
              }"
              @click="sortByDelay = !sortByDelay"
            >
              <ArrowDownUp :size="14" />
              <span>{{
                sortByDelay ? translate("按延迟排序") : translate("默认排序")
              }}</span>
            </button>
            <button
              type="button"
              class="aw-action-button focus-ring inline-flex h-8 items-center gap-1.5 px-3 text-xs"
              :disabled="!filteredGroups.length"
              @click="toggleAllExpanded"
            >
              <ChevronsDownUp v-if="allExpanded" :size="14" />
              <ChevronsUpDown v-else :size="14" />
              <span>{{
                allExpanded ? translate("全部收起") : translate("全部展开")
              }}</span>
            </button>
            <button
              type="button"
              class="aw-button aw-button-primary focus-ring inline-flex h-8 items-center gap-1.5 rounded-[var(--radius-md)] px-3 text-xs font-medium"
              :disabled="!isRunning || testingAll || !filteredGroups.length"
              @click="testVisibleGroups"
            >
              <Loader2 v-if="testingAll" :size="14" class="animate-spin" />
              <Zap v-else :size="14" />
              <span>{{
                testingAll ? translate("测速中…") : translate("全部测速")
              }}</span>
            </button>
          </div>
        </div>
      </div>

      <div
        v-if="actionError"
        role="alert"
        class="rounded-[var(--radius-md)] bg-[var(--color-error-bg)] p-3 text-xs text-[var(--color-error)]"
      >
        {{ actionError }}
      </div>

      <div v-if="filteredGroups.length" class="space-y-3">
        <!-- 桌面端双列独立瀑布流，展开大组时不产生对侧整行空白 -->
        <div v-if="twoColumns" class="grid grid-cols-2 items-start gap-3">
          <div class="flex min-w-0 flex-col gap-3">
            <ControlProxyGroupCard
              v-for="group in leftColumnGroups"
              :key="group.name"
              :group="group"
              :proxies="proxyMap"
              :proxy-rates="proxyRates"
              :expanded="isGroupExpanded(group)"
              :is-running="isRunning"
              :testing-group="groupProbes.has(group.name)"
              :testing-nodes="testingNodes"
              :saving-node="savingNode"
              :search-query="search"
              @toggle="toggleGroup"
              @select="selectNode"
              @test-group="testSingleGroup"
              @test-node="testSingleNode"
            />
          </div>
          <div class="flex min-w-0 flex-col gap-3">
            <ControlProxyGroupCard
              v-for="group in rightColumnGroups"
              :key="group.name"
              :group="group"
              :proxies="proxyMap"
              :proxy-rates="proxyRates"
              :expanded="isGroupExpanded(group)"
              :is-running="isRunning"
              :testing-group="groupProbes.has(group.name)"
              :testing-nodes="testingNodes"
              :saving-node="savingNode"
              :search-query="search"
              @toggle="toggleGroup"
              @select="selectNode"
              @test-group="testSingleGroup"
              @test-node="testSingleNode"
            />
          </div>
        </div>

        <!-- 移动端单列自适应 -->
        <div v-else class="flex flex-col gap-3">
          <ControlProxyGroupCard
            v-for="group in filteredGroups"
            :key="group.name"
            :group="group"
            :proxies="proxyMap"
            :proxy-rates="proxyRates"
            :expanded="isGroupExpanded(group)"
            :is-running="isRunning"
            :testing-group="groupProbes.has(group.name)"
            :testing-nodes="testingNodes"
            :saving-node="savingNode"
            :search-query="search"
            @toggle="toggleGroup"
            @select="selectNode"
            @test-group="testSingleGroup"
            @test-node="testSingleNode"
          />
        </div>
      </div>

      <p v-else class="py-16 text-center text-sm text-[var(--text-tertiary)]">
        {{
          !isRunning
            ? translate("核心未运行")
            : groups.length
              ? translate("没有匹配的策略组")
              : translate("当前配置暂无策略组")
        }}
      </p>
    </div>
  </Modal>
</template>
