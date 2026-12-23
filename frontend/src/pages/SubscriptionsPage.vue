<script setup lang="ts">
import CompactRow from "@/components/ui/CompactRow.vue";
import { displayLocale, translate } from "@/services/i18n";
import { mobilePickerLabel } from "@/components/ui/mobilePickers";
import { computed, onMounted, onUnmounted, ref, watch } from "vue";
import { useRouter } from "vue-router";
import {
  Edit3,
  Eye,
  FileJson,
  Plus,
  RefreshCw,
  Trash2,
  Upload,
} from "lucide-vue-next";
import PageHeader from "@/components/layout/PageHeader.vue";
import { vSpotlight } from "@/directives/spotlight";
import NodeFlagName from "@/components/NodeFlagName.vue";
import Toast from "@/components/ui/Toast.vue";
import Modal from "@/components/ui/Modal.vue";
import ConfirmDialog from "@/components/ui/ConfirmDialog.vue";
import SyncScheduleControls from "@/components/ui/SyncScheduleControls.vue";
import { api } from "@/services/api";
import { useRealtimeSocket } from "@/composables/useRealtimeSocket";
import type {
  NodeImportPreviewItem,
  Subscription,
  UserAgentOption,
  WSEvent,
  NodeFilter,
} from "@/services/types";
import { stringify as stringifyYAML } from "yaml";
const manualURL = "manual://local",
  router = useRouter(),
  subscriptions = ref<Subscription[]>([]),
  filters = ref<NodeFilter[]>([]),
  loading = ref(false),
  message = ref(""),
  formOpen = ref(false),
  importOpen = ref(false),
  editing = ref<Subscription | null>(null),
  deleteTarget = ref<Subscription | null>(null);
const name = ref(""),
  url = ref(""),
  userAgent = ref("clash-meta/2.4.0"),
  userAgentPreset = ref("clash-meta/2.4.0"),
  userAgents = ref<UserAgentOption[]>([]),
  syncMode = ref<"off" | "daily" | "weekly" | "monthly">("off"),
  syncTime = ref("00:00:00"),
  syncWeekday = ref(1),
  syncTimeout = ref(60),
  syncErrors = ref<Record<number, string>>({});
const content = ref(""),
  importing = ref(false),
  preview = ref<NodeImportPreviewItem[]>([]),
  previewLoading = ref(false),
  previewError = ref(""),
  previewDetail = ref<NodeImportPreviewItem | null>(null),
  previewFlags = ref<Record<string, string>>({}),
  detailFormat = ref<"json" | "yaml">("json"),
  savingSubscription = ref(false);
let previewRevision = 0;
const editingFilter = ref<NodeFilter | null>(null),
  filterOpen = ref(false),
  filterSaving = ref(false),
  filterError = ref(""),
  filterName = ref(""),
  filterTarget = ref("name"),
  filterPattern = ref(""),
  filterEnabled = ref(true);
const remote = computed(() =>
    subscriptions.value.filter((x) => x.url !== manualURL),
  ),
  displayed = computed(() => subscriptions.value),
  anySyncing = computed(() =>
    remote.value.some((x) => x.sync_status === "syncing"),
  ),
  toastType = computed(() =>
    /失败|错误/.test(message.value) ? "error" : "success",
  );
const modes = [
    { value: "off", label: translate("关闭自动同步") },
    { value: "daily", label: translate("每天") },
    { value: "weekly", label: translate("每周") },
    { value: "monthly", label: translate("每月") },
  ],
  weekdays = [1, 2, 3, 4, 5, 6, 7].map((value, i) => ({
    value,
    label: translate("周{0}", "一二三四五六日"[i]),
  })),
  targets = [
    ["all", translate("全部字段")],
    ["name", translate("节点名称")],
    ["type", translate("协议类型")],
    ["server", translate("服务器地址")],
    ["raw", translate("原始内容")],
    ["raw_json", translate("解析 JSON")],
  ];
const show = (s: string) => (message.value = s),
  formatTime = (v: number) =>
    v > 0
      ? new Date(v).toLocaleString(displayLocale.value, { hourCycle: "h23" })
      : "--",
  traffic = (x: Subscription) =>
    x.traffic_total_bytes > 0
      ? `${(x.traffic_used_bytes / 1073741824).toFixed(1)} GB / ${(x.traffic_total_bytes / 1073741824).toFixed(1)} GB`
      : "--";
const schedule = (x: Subscription) =>
  x.sync_mode === "daily"
    ? translate("每天 {0}", x.sync_time)
    : x.sync_mode === "weekly"
      ? translate(
          "每周{0} {1}",
          weekdays.find((w) => w.value === x.sync_weekday)?.label || "",
          x.sync_time,
        )
      : x.sync_mode === "monthly"
        ? translate("每月{0}号 {1}", x.sync_weekday || 1, x.sync_time)
        : translate("关闭");
async function load() {
  loading.value = true;
  try {
    subscriptions.value = await api.getSubscriptions();
  } catch (e: any) {
    show(translate("加载失败: {0}", e.message));
  } finally {
    loading.value = false;
  }
}
async function loadFilters() {
  try {
    filters.value = await api.getNodeFilters();
  } catch (e: any) {
    show(translate("过滤规则加载失败: {0}", e.message));
  }
}
function setUA(v: string) {
  userAgentPreset.value =
    v === "clash-meta/2.4.0" || userAgents.value.some((x) => x.value === v)
      ? v
      : "__custom__";
  userAgent.value = v || "clash-meta/2.4.0";
}
function openCreate() {
  editing.value = null;
  name.value = "";
  url.value = "";
  setUA("clash-meta/2.4.0");
  syncMode.value = "off";
  syncTime.value = "00:00:00";
  syncWeekday.value = 1;
  syncTimeout.value = 60;
  formOpen.value = true;
}
function openEdit(x: Subscription) {
  editing.value = x;
  name.value = x.name;
  url.value = x.url;
  setUA(x.user_agent);
  syncMode.value = (
    ["daily", "weekly", "monthly"].includes(x.sync_mode) ? x.sync_mode : "off"
  ) as any;
  syncTime.value = x.sync_time || "00:00:00";
  syncWeekday.value = x.sync_weekday || 1;
  syncTimeout.value = x.sync_timeout_seconds || 60;
  formOpen.value = true;
}
async function save() {
  if (savingSubscription.value) return;
  savingSubscription.value = true;
  try {
    const p = {
      name: name.value,
      url: url.value,
      user_agent: userAgent.value,
      sync_mode: syncMode.value,
      sync_time: syncMode.value === "off" ? "" : syncTime.value,
      sync_weekday: ["weekly", "monthly"].includes(syncMode.value)
        ? syncWeekday.value
        : 0,
      sync_timeout_seconds: syncTimeout.value,
    };
    editing.value
      ? await api.updateSubscription(editing.value.id, p)
      : await api.createSubscription(p);
    show(
      editing.value
        ? translate("订阅已更新")
        : translate("订阅已添加，正在同步节点"),
    );
    formOpen.value = false;
    await load();
  } catch (e: any) {
    show(translate("保存失败: {0}", e.message));
  } finally {
    savingSubscription.value = false;
  }
}
async function syncOne(x: Subscription) {
  x.sync_status = "syncing";
  x.sync_progress = 0;
  delete syncErrors.value[x.id];
  try {
    await api.syncSubscription(x.id);
  } catch (e: any) {
    x.sync_status = "failed";
    syncErrors.value[x.id] = e.message;
    show(translate("同步失败: {0}", e.message));
  }
}
async function syncAll() {
  remote.value.forEach((x) => {
    x.sync_status = "syncing";
    x.sync_progress = 0;
  });
  syncErrors.value = {};
  try {
    await api.syncAllSubscriptions();
  } catch (e: any) {
    show(translate("同步失败: {0}", e.message));
    await load();
  }
}
async function parse(silent = false) {
  if (!content.value.trim() || importing.value) return;
  clearTimeout(debounce);
  const revision = ++previewRevision;
  preview.value = [];
  previewLoading.value = true;
  previewError.value = "";
  try {
    const r = await api.previewImportNodes({ content: content.value });
    if (revision !== previewRevision) return;
    preview.value = r.items;
    void api
      .inferNodeFlags(
        r.items.map((node) => ({
          key: node.uid,
          name: node.name,
          server: node.server,
        })),
      )
      .then((inferred) => {
        if (revision !== previewRevision) return;
        previewFlags.value = Object.fromEntries(
          inferred.items.map((item) => [item.key, item.flag]),
        );
      })
      .catch(() => {
        // Flag decoration is optional and must not invalidate a parsed import.
      });
    if (!silent) show(translate("预览完成：识别到 {0} 个节点", r.count));
  } catch (e: any) {
    if (revision !== previewRevision) return;
    preview.value = [];
    silent
      ? (previewError.value = e.message)
      : show(translate("节点预览失败: {0}", e.message));
  } finally {
    if (revision === previewRevision) previewLoading.value = false;
  }
}
async function importNodes() {
  if (importing.value || previewLoading.value || !preview.value.length) return;
  importing.value = true;
  try {
    const r = await api.importNodes({ content: content.value });
    show(
      translate(
        "手动导入完成：导入 {0} 个节点{1}",
        r.imported,
        r.warning ? `；${r.warning}` : "",
      ),
    );
    content.value = "";
    preview.value = [];
    importOpen.value = false;
    await load();
  } catch (e: any) {
    show(translate("手动导入失败: {0}", e.message));
  } finally {
    importing.value = false;
  }
}
async function remove() {
  if (!deleteTarget.value) return;
  try {
    await api.deleteSubscription(deleteTarget.value.id);
    show(
      deleteTarget.value.url === manualURL
        ? translate("本地订阅节点已清空")
        : translate("订阅已删除"),
    );
    deleteTarget.value = null;
    await load();
  } catch (e: any) {
    show(translate("删除失败: {0}", e.message));
  }
}
function openFilter(filter: NodeFilter | null = null) {
  editingFilter.value = filter;
  filterName.value = filter?.name || "";
  filterTarget.value = filter?.target || "name";
  filterPattern.value = filter?.pattern || "";
  filterEnabled.value = filter?.enabled ?? true;
  filterError.value = "";
  filterOpen.value = true;
}
async function saveFilter() {
  if (filterSaving.value) return;
  filterError.value = "";
  if (!filterName.value.trim() || !filterPattern.value.trim()) {
    filterError.value = translate("请填写规则名称和正则表达式");
    return;
  }
  filterSaving.value = true;
  try {
    const p = {
      name: filterName.value,
      target: filterTarget.value,
      pattern: filterPattern.value,
      enabled: filterEnabled.value,
    };
    editingFilter.value
      ? await api.updateNodeFilter(editingFilter.value.id, p)
      : await api.createNodeFilter(p);
    show(
      editingFilter.value
        ? translate("过滤规则已更新")
        : translate("过滤规则已添加"),
    );
    filterOpen.value = false;
    await loadFilters();
  } catch (e: any) {
    filterError.value = translate("过滤规则保存失败: {0}", e.message);
  } finally {
    filterSaving.value = false;
  }
}
async function deleteFilter(x: NodeFilter) {
  try {
    await api.deleteNodeFilter(x.id);
    show(translate("过滤规则已删除"));
    await loadFilters();
  } catch (e: any) {
    show(translate("过滤规则删除失败: {0}", e.message));
  }
}
useRealtimeSocket((event: WSEvent) => {
  if (event.type !== "subscription.sync") return;
  const d: any = event.data;
  if (!d.id) return;
  if (d.error || d.warning) syncErrors.value[d.id] = d.error || d.warning;
  else delete syncErrors.value[d.id];
  const x = subscriptions.value.find((i) => i.id === d.id);
  if (x)
    Object.assign(x, {
      sync_status: d.status ?? x.sync_status,
      sync_progress: d.progress ?? x.sync_progress,
      node_count: d.node_count ?? x.node_count,
      traffic_used_bytes: d.traffic_used_bytes ?? x.traffic_used_bytes,
      traffic_total_bytes: d.traffic_total_bytes ?? x.traffic_total_bytes,
      expire_at: d.expire_at ?? x.expire_at,
      last_sync_at: d.last_sync_at ?? x.last_sync_at,
    });
});
let poll: number | undefined, debounce: number | undefined;
watch(anySyncing, (v) => {
  if (poll) clearInterval(poll);
  if (v)
    poll = window.setInterval(
      () =>
        api
          .getSubscriptions()
          .then((x) => (subscriptions.value = x))
          .catch(() => {}),
      1000,
    );
});
watch(
  content,
  (v) => {
    clearTimeout(debounce);
    ++previewRevision;
    preview.value = [];
    previewFlags.value = {};
    previewError.value = "";
    previewLoading.value = false;
    if (v.trim()) debounce = window.setTimeout(() => parse(true), 700);
  },
  { flush: "sync" },
);
onMounted(async () => {
  await Promise.all([load(), loadFilters()]);
  userAgents.value = await api.getSubscriptionUserAgents().catch(() => []);
});
onUnmounted(() => {
  ++previewRevision;
  if (poll) clearInterval(poll);
  clearTimeout(debounce);
});
const pretty = (s: string) => {
    try {
      return JSON.stringify(JSON.parse(s || "{}"), null, 2);
    } catch {
      return s;
    }
  },
  yaml = (s: string) => {
    try {
      return stringifyYAML(JSON.parse(s || "{}"));
    } catch {
      return s;
    }
  };
</script>
<template>
  <div class="space-y-4">
    <PageHeader :title="translate('订阅管理')" /><Toast
      :message="message"
      :type="toastType"
      @dismiss="message = ''"
    />
    <section
      v-spotlight
      class="rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5"
    >
      <div class="mb-4 flex flex-wrap justify-between gap-3">
        <p class="text-sm text-[var(--text-secondary)]">
          {{ translate("管理外部订阅源，用于从第三方订阅同步节点") }}
        </p>
        <div class="flex flex-wrap gap-2">
          <button class="aw-action-button" @click="openCreate">
            <Plus :size="17" /></button
          ><button
            class="aw-action-button"
            :disabled="anySyncing || !remote.length"
            @click="syncAll"
          >
            <RefreshCw :size="15" />{{ translate("同步所有订阅") }}
          </button>
          <button class="aw-action-button" @click="importOpen = true">
            <Upload :size="15" />{{ translate("本地订阅导入") }}
          </button>
        </div>
      </div>
      <div
        class="aw-mobile-table-wrap overflow-x-auto border border-[var(--border-default)]"
      >
        <table
          class="aw-data-table aw-fold-table aw-with-metric min-w-[1100px]"
        >
          <thead>
            <tr>
              <th class="aw-mobile-name">{{ translate("名称") }}</th>
              <th>{{ translate("订阅链接") }}</th>
              <th class="aw-mobile-metric">{{ translate("节点数") }}</th>
              <th>{{ translate("流量使用") }}</th>
              <th>{{ translate("到期时间") }}</th>
              <th>{{ translate("最后同步") }}</th>
              <th>{{ translate("同步周期") }}</th>
              <th class="aw-mobile-status">{{ translate("状态") }}</th>
              <th>{{ translate("操作") }}</th>
            </tr>
          </thead>
          <tbody>
            <tr v-if="!displayed.length">
              <td colspan="9" class="py-14 text-center">
                {{ loading ? translate("加载中...") : translate("暂无订阅") }}
              </td>
            </tr>
            <CompactRow
              v-for="x in displayed"
              v-else
              :key="x.id"
              :label="x.name"
            >
              <td class="aw-mobile-name">
                {{ x.url === manualURL ? translate("本地节点源") : x.name }}
              </td>
              <td
                :data-label="translate('订阅链接')"
                class="max-w-[260px] truncate"
              >
                {{ x.url === manualURL ? translate("本地导入") : x.url }}
              </td>
              <td class="aw-mobile-metric">
                <button
                  :disabled="!x.node_count"
                  @click="router.push(`/nodes?subscription_id=${x.id}`)"
                >
                  {{ x.node_count }}
                </button>
              </td>
              <td :data-label="translate('流量使用')">
                {{ x.url === manualURL ? "--" : traffic(x) }}
              </td>
              <td :data-label="translate('到期时间')">
                {{ x.url === manualURL ? "--" : formatTime(x.expire_at) }}
              </td>
              <td :data-label="translate('最后同步')">
                {{ x.url === manualURL ? "--" : formatTime(x.last_sync_at) }}
              </td>
              <td :data-label="translate('同步周期')">
                {{ x.url === manualURL ? translate("本地") : schedule(x) }}
              </td>
              <td class="aw-mobile-status">
                <span :title="syncErrors[x.id]">{{
                  x.url === manualURL
                    ? translate("本地")
                    : x.sync_status === "syncing"
                      ? translate(
                          "同步中 {0}%",
                          Math.round(x.sync_progress || 0),
                        )
                      : x.sync_status === "failed"
                        ? translate("失败")
                        : translate("已更新")
                }}</span>
                <div
                  class="aw-row-extra max-w-[180px] truncate text-xs text-red-400"
                >
                  {{ syncErrors[x.id] }}
                </div>
              </td>
              <td class="aw-mobile-actions">
                <div class="flex gap-2">
                  <button
                    :disabled="
                      x.url === manualURL || x.sync_status === 'syncing'
                    "
                    @click="openEdit(x)"
                  >
                    <Edit3 :size="14" /></button
                  ><button
                    :disabled="
                      x.url === manualURL || x.sync_status === 'syncing'
                    "
                    @click="syncOne(x)"
                  >
                    <RefreshCw :size="14" /></button
                  ><button
                    :disabled="
                      x.sync_status === 'syncing' ||
                      (x.url === manualURL && !x.node_count)
                    "
                    @click="deleteTarget = x"
                  >
                    <Trash2 :size="14" />
                  </button>
                </div>
              </td>
            </CompactRow>
          </tbody>
        </table>
      </div>
    </section>
    <Modal
      :open="importOpen && !previewDetail"
      :title="translate('本地订阅导入')"
      size="xl"
      :closable="!importing"
      @close="importOpen = false"
    >
      <p class="mb-4 text-xs text-[var(--text-secondary)]">
        {{
          translate(
            "支持 URI List、Clash YAML 和 sing-box JSON；UID 已存在时追加/更新。",
          )
        }}
      </p>
      <div class="mb-3 flex flex-wrap justify-end gap-2">
        <button
          class="aw-action-button"
          :disabled="importing || !content.trim()"
          @click="
            content = '';
            preview = [];
          "
        >
          <Trash2 :size="14" />{{ translate("清空") }}</button
        ><button
          class="aw-action-button"
          :disabled="importing || !content.trim() || previewLoading"
          @click="parse(false)"
        >
          <FileJson :size="15" />{{
            previewLoading ? translate("预览中...") : translate("节点预览")
          }}</button
        ><button
          class="aw-action-button"
          :disabled="importing || previewLoading || !preview.length"
          @click="importNodes"
        >
          <Upload :size="15" />{{
            importing ? translate("导入中...") : translate("导入节点")
          }}
        </button>
      </div>
      <div class="grid gap-4 md:grid-cols-[3fr_2fr]">
        <textarea
          v-model="content"
          rows="12"
          class="aw-input min-h-[300px] w-full min-w-0 font-mono"
          :aria-label="translate('本地订阅内容')"
          :disabled="importing"
          :placeholder="translate('粘贴 URI / Clash YAML / sing-box JSON')"
        />
        <aside
          class="min-h-[300px] min-w-0 overflow-auto rounded-md border border-[var(--border-default)] p-4"
        >
          <p class="mb-3 text-xs">
            {{
              preview.length
                ? translate("已识别 {0} 个节点", preview.length)
                : previewError || translate("粘贴后自动解析")
            }}
          </p>
          <button
            v-for="x in preview.slice(0, 50)"
            :key="x.uid"
            class="mb-2 flex w-full justify-between rounded border border-[var(--border-default)] p-2 text-left"
            @click="previewDetail = x"
          >
            <span class="flex min-w-0 items-center gap-1">
              <NodeFlagName
                :name="x.name"
                :flag="previewFlags[x.uid]"
                class="min-w-0 flex-1"
              />
              <span class="shrink-0">· {{ x.type }}</span>
            </span>
            <Eye :size="13" />
          </button>
        </aside>
      </div>
      <template #footer>
        <button
          class="aw-action-button"
          :disabled="importing"
          @click="importOpen = false"
        >
          {{ translate("关闭") }}
        </button>
      </template>
    </Modal>
    <section
      v-spotlight
      class="rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5"
    >
      <div class="mb-4 flex items-center justify-between gap-3">
        <h2 class="font-semibold">{{ translate("节点过滤规则") }}</h2>
        <button class="aw-action-button" @click="openFilter()">
          <Plus :size="15" />{{ translate("添加规则") }}
        </button>
      </div>
      <div class="aw-mobile-table-wrap overflow-x-auto">
        <table class="aw-data-table aw-fold-table aw-with-metric min-w-[680px]">
          <thead>
            <tr>
              <th class="aw-mobile-name">{{ translate("名称") }}</th>
              <th class="aw-mobile-metric">{{ translate("目标字段") }}</th>
              <th>{{ translate("正则") }}</th>
              <th class="aw-mobile-status">{{ translate("状态") }}</th>
              <th>{{ translate("操作") }}</th>
            </tr>
          </thead>
          <tbody>
            <tr v-if="!filters.length">
              <td colspan="5" class="py-10 text-center">
                {{ translate("暂无过滤规则") }}
              </td>
            </tr>
            <CompactRow v-for="x in filters" v-else :key="x.id" :label="x.name">
              <td class="aw-mobile-name">{{ x.name }}</td>
              <td class="aw-mobile-metric">
                {{ targets.find((t) => t[0] === x.target)?.[1] || x.target }}
              </td>
              <td :data-label="translate('正则')" class="font-mono">
                {{ x.pattern }}
              </td>
              <td class="aw-mobile-status">
                <button
                  @click="
                    api
                      .updateNodeFilter(x.id, { ...x, enabled: !x.enabled })
                      .then(loadFilters)
                  "
                >
                  {{ x.enabled ? translate("启用") : translate("停用") }}
                </button>
              </td>
              <td class="aw-mobile-actions">
                <button @click="openFilter(x)">{{ translate("编辑") }}</button>
                <button @click="deleteFilter(x)">
                  {{ translate("删除") }}
                </button>
              </td>
            </CompactRow>
          </tbody>
        </table>
      </div>
    </section>
    <Modal
      :open="filterOpen"
      :title="
        editingFilter ? translate('编辑过滤规则') : translate('添加过滤规则')
      "
      :closable="!filterSaving"
      @close="filterOpen = false"
    >
      <form
        id="node-filter-form"
        class="space-y-4"
        @submit.prevent="saveFilter"
      >
        <label class="block text-sm">
          {{ translate("规则名称") }}
          <input
            v-model="filterName"
            class="aw-input mt-2 w-full"
            :placeholder="translate('规则名称')"
            :disabled="filterSaving"
            required
          />
        </label>
        <label class="block text-sm">
          {{ translate("目标字段") }}
          <select
            v-model="filterTarget"
            class="aw-input mt-2 w-full"
            :disabled="filterSaving"
          >
            <option v-for="x in targets" :key="x[0]" :value="x[0]">
              {{ x[1] }}
            </option>
          </select>
        </label>
        <label class="block text-sm">
          {{ translate("正则表达式") }}
          <input
            v-model="filterPattern"
            class="aw-input mt-2 w-full font-mono"
            :placeholder="translate('Go 正则表达式')"
            :disabled="filterSaving"
            required
          />
        </label>
        <label class="flex items-center gap-2 text-sm">
          <input
            v-model="filterEnabled"
            type="checkbox"
            :disabled="filterSaving"
          />{{ translate("启用") }}
        </label>
        <p
          v-if="filterError"
          role="alert"
          class="text-sm text-[var(--color-error)]"
        >
          {{ filterError }}
        </p>
      </form>
      <template #footer>
        <button
          class="aw-action-button"
          :disabled="filterSaving"
          @click="filterOpen = false"
        >
          {{ translate("取消") }}
        </button>
        <button
          class="aw-action-button"
          type="submit"
          form="node-filter-form"
          :disabled="filterSaving"
        >
          {{
            filterSaving
              ? translate("保存中...")
              : editingFilter
                ? translate("保存")
                : translate("导入规则")
          }}
        </button>
      </template>
    </Modal>
    <Modal
      :open="formOpen"
      :title="editing ? translate('编辑订阅') : translate('添加订阅')"
      :closable="!savingSubscription"
      @close="formOpen = false"
      ><fieldset :disabled="savingSubscription" class="space-y-3">
        <input
          v-model="name"
          class="aw-input w-full"
          :placeholder="translate('名称')"
        /><input
          v-model="url"
          class="aw-input w-full"
          placeholder="https://..."
        /><select
          v-model="userAgentPreset"
          :aria-label="mobilePickerLabel('User-Agent')"
          class="aw-input w-full"
          @change="
            userAgentPreset !== '__custom__' && (userAgent = userAgentPreset)
          "
        >
          <option v-for="x in userAgents" :key="x.value" :value="x.value">
            {{ x.label }} - {{ x.value }}
          </option>
          <option value="__custom__">{{ translate("自定义") }}</option></select
        ><input
          v-if="userAgentPreset === '__custom__'"
          v-model="userAgent"
          class="aw-input w-full"
        /><SyncScheduleControls
          :value="{
            sync_mode: syncMode,
            sync_time: syncTime,
            sync_weekday: syncWeekday,
          }"
          :sync-modes="modes"
          :weekdays="[]"
          :weekday-options="weekdays"
          @change="
            (p) => {
              if (p.sync_mode !== undefined) syncMode = p.sync_mode;
              if (p.sync_time !== undefined) syncTime = p.sync_time;
              if (p.sync_weekday !== undefined) syncWeekday = p.sync_weekday;
            }
          "
        /><input
          v-model.number="syncTimeout"
          type="number"
          min="5"
          max="300"
          class="aw-input w-full"
        />
      </fieldset>
      <template #footer
        ><button
          class="aw-action-button"
          :disabled="savingSubscription"
          @click="formOpen = false"
        >
          {{ translate("取消") }}</button
        ><button
          class="aw-action-button"
          :disabled="savingSubscription"
          @click="save"
        >
          {{ savingSubscription ? translate("保存中...") : translate("保存") }}
        </button></template
      ></Modal
    >
    <Modal
      :open="!!previewDetail"
      :title="translate('节点配置详情')"
      size="xl"
      @close="previewDetail = null"
      ><template v-if="previewDetail"
        ><div class="mb-3 flex gap-2">
          <button @click="detailFormat = 'json'">JSON</button
          ><button @click="detailFormat = 'yaml'">YAML</button>
        </div>
        <pre
          class="max-h-[58vh] overflow-auto rounded bg-[var(--bg-base)] p-4 text-xs"
          >{{
            detailFormat === "json"
              ? pretty(previewDetail.raw_json)
              : yaml(previewDetail.raw_json)
          }}</pre>
      </template></Modal
    ><ConfirmDialog
      :open="!!deleteTarget"
      :title="
        deleteTarget?.url === manualURL
          ? translate('清空本地节点')
          : translate('删除订阅')
      "
      :message="
        deleteTarget?.url === manualURL
          ? translate(
              '确定清空本地订阅中的 {0} 个节点？',
              deleteTarget?.node_count,
            )
          : translate('确定删除订阅「{0}」？', deleteTarget?.name)
      "
      :confirm-text="translate('确认')"
      @confirm="remove"
      @cancel="deleteTarget = null"
    />
  </div>
</template>
