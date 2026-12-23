<script setup lang="ts">
import CompactRow from "@/components/ui/CompactRow.vue";
import { translate } from "@/services/i18n";
import { mobilePickerLabel } from "@/components/ui/mobilePickers";
import { computed, onMounted, ref } from "vue";
import { GripVertical, LockKeyhole, Plus, Trash2 } from "lucide-vue-next";
import PageHeader from "@/components/layout/PageHeader.vue";
import { vSpotlight } from "@/directives/spotlight";
import Toast from "@/components/ui/Toast.vue";
import ConfirmDialog from "@/components/ui/ConfirmDialog.vue";
import OrderButtons from "@/components/ui/OrderButtons.vue";
import { authenticatedFetch } from "@/services/apiAuth";
import { verifiedReorder } from "@/services/verifiedReorder";
import { useTableRowSort } from "@/composables/useTableRowSort";
import DNSRuleFormModal from "./dns/DNSRuleFormModal.vue";
import DNSServerFormModal from "./dns/DNSServerFormModal.vue";
import DNSModeCard from "./dns/DNSModeCard.vue";
import DNSGlobalSettingsCard from "./dns/DNSGlobalSettingsCard.vue";
import DNSHostsCard from "./dns/DNSHostsCard.vue";
import { requireCurrentDnsRow } from "./dns/currentDnsRow";
import {
  conditions,
  readDnsObject,
  readMatches,
  writeMatches,
  type DnsRuleDraft,
  dnsDefaults as defaults,
  isDnsSettings,
  sameDnsSettings,
  sameDnsRow,
} from "./dns/dnsDraft";
interface Server {
  options_json?: string;
  id: number;
  tag: string;
  enabled: boolean;
  server_type: string;
  address: string;
  address_resolver: string;
  address_strategy: string;
  strategy: string;
  detour: string;
  client_subnet: string;
  priority: number;
}
interface Rule {
  id: number;
  enabled: boolean;
  priority: number;
  rule_type?: string;
  conditions_json: string;
  server: string;
  disable_cache: boolean;
  rewrite_ttl: number;
  client_subnet: string;
}
interface Col {
  name: string;
  enabled: boolean;
}
const servers = ref<Server[]>([]),
  rules = ref<Rule[]>([]),
  collections = ref<Col[]>([]),
  global = ref({ ...defaults }),
  mode = ref(modeFields(defaults)),
  saved = ref<typeof defaults | null>(null),
  loading = ref(true),
  message = ref(""),
  messageType = ref<"success" | "error">("success"),
  serverForm = ref<Partial<Server> | null>(null),
  serverSaving = ref(false),
  ruleForm = ref<DnsRuleDraft | null>(null),
  ruleSaving = ref(false),
  globalSaving = ref(false),
  globalError = ref(""),
  confirmReload = ref(false),
  serverOrderPending = ref(false),
  ruleOrderPending = ref(false),
  deletingServer = ref<Server | null>(null),
  deletingRule = ref<Rule | null>(null),
  deletingBusy = ref(false);
const serverBusy = computed(
  () => serverSaving.value || serverOrderPending.value || deletingBusy.value,
);
const ruleBusy = computed(
  () => ruleSaving.value || ruleOrderPending.value || deletingBusy.value,
);
const {
  tableBody: serverTableBody,
  displayItems: displayServers,
  draggingId: draggingServerID,
  start: startServerSort,
  keydown: serverSortKeydown,
} = useTableRowSort(
  () => servers.value,
  () => serverBusy.value,
  reorderServers,
  isLegacyFakeIPServer,
);

function setServerTableBody(element: unknown) {
  serverTableBody.value =
    element instanceof HTMLTableSectionElement ? element : null;
}
let loadRevision = 0;
const types = [
    "udp",
    "tcp",
    "https",
    "tls",
    "quic",
    "h3",
    "local",
    "hosts",
    "dhcp",
    "rcode",
  ],
  strategies = {
    prefer_ipv4: mobilePickerLabel("优先 IPv4") ?? "prefer_ipv4",
    prefer_ipv6: mobilePickerLabel("优先 IPv6") ?? "prefer_ipv6",
    ipv4_only: mobilePickerLabel("仅 IPv4") ?? "ipv4_only",
    ipv6_only: mobilePickerLabel("仅 IPv6") ?? "ipv6_only",
  },
  presets = [
    [
      translate("阿里 DoH"),
      "dns_ali",
      "https",
      "https://dns.alidns.com/dns-query",
      "",
    ],
    [translate("阿里 DNS UDP"), "dns_ali_udp", "udp", "223.5.5.5", ""],
    [translate("阿里 DNS UDP 备用"), "dns_ali_udp_2", "udp", "223.6.6.6", ""],
    [
      translate("腾讯 DNSPod DoH"),
      "dns_tencent",
      "https",
      "https://doh.pub/dns-query",
      "",
    ],
    [
      translate("腾讯 DNSPod UDP"),
      "dns_tencent_udp",
      "udp",
      "119.29.29.29",
      "",
    ],
    [
      translate("腾讯 DNSPod UDP 备用"),
      "dns_tencent_udp_2",
      "udp",
      "119.28.28.28",
      "",
    ],
    [
      "Cloudflare DoH",
      "dns_cloudflare",
      "https",
      "https://cloudflare-dns.com/dns-query",
      "proxy",
    ],
    [
      "Google DoH",
      "dns_google",
      "https",
      "https://dns.google/dns-query",
      "proxy",
    ],
    [
      "Quad9 DoH",
      "dns_quad9",
      "https",
      "https://dns.quad9.net/dns-query",
      "proxy",
    ],
    ["114 DNS UDP", "dns_114", "udp", "114.114.114.114", ""],
    [translate("百度 DNS UDP"), "dns_baidu", "udp", "180.76.76.76", ""],
    [translate("移动 DNS UDP"), "dns_mobile", "udp", "211.136.192.6", ""],
    [translate("联通 DNS UDP"), "dns_unicom", "udp", "123.125.81.6", ""],
    [translate("电信 DNS UDP"), "dns_telecom", "udp", "202.96.128.86", ""],
  ],
  preset = ref(0);
async function request(url: string, init?: RequestInit) {
  const r = await authenticatedFetch(url, init);
  const x = await r.json().catch(() => null);
  if (!r.ok) throw new Error(x?.error?.message || r.statusText);
  return x;
}
const show = (s: string, t: "success" | "error" = "success") => {
  message.value = s;
  messageType.value = t;
};

function modeFields(settings: typeof defaults) {
  const { fakeip_enabled, fakeip_inet4_range, fakeip_inet6_range } = settings;
  return { fakeip_enabled, fakeip_inet4_range, fakeip_inet6_range };
}

// A reload after any DNS write must not discard edits on the other card.
function refreshDraft<T extends object>(draft: T, previous: T, next: T) {
  for (const key of Object.keys(next) as (keyof T)[]) {
    if (draft[key] === previous[key]) draft[key] = next[key];
  }
}

async function readGlobal() {
  const data = await request("/api/v1/dns/global");
  if (!isDnsSettings(data))
    throw new Error(translate("DNS 全局设置不完整，已停止保存。"));
  return data;
}

async function load(discardDrafts = false) {
  const revision = ++loadRevision;
  if (discardDrafts) loading.value = true;
  try {
    const [a, b, c, d] = await Promise.all([
      request("/api/v1/dns/servers"),
      request("/api/v1/dns/rules"),
      readGlobal(),
      request("/api/v1/collections").catch(() => []),
    ]);
    if (revision !== loadRevision) return;
    if (!serverOrderPending.value) servers.value = Array.isArray(a) ? a : [];
    if (!ruleOrderPending.value) rules.value = Array.isArray(b) ? b : [];
    collections.value = Array.isArray(d) ? d : [];
    if (discardDrafts || !saved.value) {
      global.value = { ...c };
      mode.value = modeFields(c);
      saved.value = c;
      globalError.value = "";
      return;
    }
    if (globalError.value) return;
    const previous = saved.value;
    // A background reload must not make a conflicting draft look current.
    if (
      !sameDnsSettings(previous, c) &&
      (!sameDnsSettings(global.value, previous) ||
        Object.entries(modeFields(previous)).some(
          ([key, value]) =>
            mode.value[key as keyof typeof mode.value] !== value,
        ))
    ) {
      globalError.value = translate(
        "DNS 设置已在其他页面更改，未保存。请重新加载后核对。",
      );
      return;
    }
    refreshDraft(global.value, previous, c);
    refreshDraft(mode.value, modeFields(previous), modeFields(c));
    saved.value = c;
  } catch (e: any) {
    if (revision === loadRevision)
      globalError.value = translate("加载失败: {0}", e.message);
  } finally {
    if (revision === loadRevision) loading.value = false;
  }
}
const detours = computed(() => [
    "",
    "direct",
    "proxy",
    ...collections.value.filter((x) => x.enabled).map((x) => x.name),
  ]),
  matchingRules = computed(() =>
    rules.value.filter((rule) => !hasLegacyOutboundCondition(rule)),
  ),
  conditionText = (r: Rule) => {
    try {
      const x = JSON.parse(r.conditions_json);
      return Object.keys(x)
        .map((k) => `${k}: ${JSON.stringify(x[k])}`)
        .join(", ");
    } catch {
      return translate("(空)");
    }
  };
function hasLegacyOutboundCondition(rule: Rule) {
  try {
    const conditions = JSON.parse(rule.conditions_json || "{}");
    return Object.prototype.hasOwnProperty.call(conditions, "outbound");
  } catch {
    return false;
  }
}
function isLegacyFakeIPServer(server: Server) {
  return server.server_type === "fakeip";
}
function isLegacyFakeIPRule(rule: Rule) {
  return (
    rule.server === "fakeip" ||
    servers.value.some(
      (server) => isLegacyFakeIPServer(server) && server.tag === rule.server,
    )
  );
}
async function saveGlobal(section: "global" | "mode") {
  if (globalSaving.value || !saved.value || globalError.value) return;
  const snapshot = saved.value;
  // The endpoint replaces the whole document, even for a single-card save.
  const payload =
    section === "mode"
      ? { ...saved.value, ...mode.value }
      : { ...global.value, ...modeFields(saved.value) };
  if (!payload.fakeip_enabled) payload.reverse_mapping = true;
  globalSaving.value = true;
  try {
    const current = await readGlobal();
    if (!sameDnsSettings(current, snapshot)) {
      globalError.value = translate(
        "DNS 设置已在其他页面更改，未保存。请重新加载后核对。",
      );
      return;
    }
    const result = await request("/api/v1/dns/global", {
      method: "PUT",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload),
    });
    if (result?.success !== true) {
      globalError.value = translate(
        "保存请求已完成，但无法核实结果，请重新读取",
      );
      return;
    }
    Object.assign(global.value, modeFields(payload));
    if (!payload.fakeip_enabled) global.value.reverse_mapping = true;
    saved.value = payload;
    show(translate("DNS 设置已保存，将自动应用"));
    await load();
  } catch (e: any) {
    show(translate("保存失败: {0}", e.message), "error");
  } finally {
    globalSaving.value = false;
  }
}
let originalServer: Server;
let originalRule: Rule;
function editServer(server: Server) {
  originalServer = server;
  serverForm.value = { ...server };
}
function newServer() {
  serverForm.value = {
    enabled: true,
    server_type: "https",
    tag: "",
    address: "",
    address_resolver: "",
    address_strategy: "",
    strategy: "",
    detour: "",
    client_subnet: "",
  };
}
function serverPayload({ options_json, ...server }: Partial<Server>) {
  const options = readDnsObject(options_json || "{}");
  if (!options)
    throw new Error(translate("无法读取 DNS 服务器扩展选项，已取消修改"));
  return { ...server, options };
}
async function saveServer() {
  const s = serverForm.value;
  if (!s || serverBusy.value) return;
  serverSaving.value = true;
  try {
    if (s.id) await requireCurrentDnsRow("servers", originalServer, load);
    await request(
      s.id ? `/api/v1/dns/servers/${s.id}` : "/api/v1/dns/servers",
      {
        method: s.id ? "PUT" : "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(serverPayload(s)),
      },
    );
    show(s.id ? translate("DNS 服务器已更新") : translate("DNS 服务器已添加"));
    serverForm.value = null;
    await load();
  } catch (e: any) {
    show(translate("保存失败: {0}", e.message), "error");
  } finally {
    serverSaving.value = false;
  }
}
async function addPreset() {
  if (serverSaving.value) return;
  serverSaving.value = true;
  const x = presets[preset.value];
  try {
    await request("/api/v1/dns/servers", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        tag: x[1],
        enabled: true,
        server_type: x[2],
        address: x[3],
        detour: x[4],
        options: {},
      }),
    });
    show(translate("{0} 已加入", x[0]));
    await load();
  } catch (e: any) {
    show(translate("加入内置 Server 失败: {0}", e.message), "error");
  } finally {
    serverSaving.value = false;
  }
}
function removeServer(s: Server) {
  if (deletingBusy.value) return;
  deletingServer.value = s;
}
async function confirmRemoveServer() {
  const s = deletingServer.value;
  if (!s || deletingBusy.value) return;
  deletingBusy.value = true;
  deletingServer.value = null;
  try {
    await requireCurrentDnsRow("servers", s, load);
    await request(`/api/v1/dns/servers/${s.id}`, { method: "DELETE" });
    show(translate("DNS 服务器已删除"));
    await load();
  } catch (e: any) {
    show(translate("删除失败: {0}", e.message), "error");
  } finally {
    deletingBusy.value = false;
  }
}
async function toggleServer(s: Server) {
  if (serverBusy.value) return;
  serverSaving.value = true;
  try {
    const body = JSON.stringify(serverPayload({ ...s, enabled: !s.enabled }));
    await requireCurrentDnsRow("servers", s, load);
    await request(`/api/v1/dns/servers/${s.id}`, {
      method: "PUT",
      headers: { "Content-Type": "application/json" },
      body,
    });
    await load();
  } catch (e: any) {
    show(translate("状态更新失败: {0}", e.message), "error");
  } finally {
    serverSaving.value = false;
  }
}
function swapped<T>(items: T[], index: number, direction: -1 | 1) {
  const target = index + direction;
  if (target < 0 || target >= items.length) return null;
  const next = [...items];
  [next[index], next[target]] = [next[target], next[index]];
  return next;
}
function saveOrder<T extends Server | Rule>(
  list: "servers" | "rules",
  previous: T[],
  ids: number[],
) {
  const url = `/api/v1/dns/${list}`;
  return verifiedReorder<T>(
    previous,
    ids,
    () => request(url),
    () =>
      request(`${url}/reorder`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(ids),
      }),
    sameDnsRow,
  );
}
async function reorderServers(ids: number[]) {
  if (serverBusy.value) return;
  const previous = servers.value;
  const byID = new Map(previous.map((server) => [server.id, server]));
  if (
    ids.length !== previous.length ||
    new Set(ids).size !== ids.length ||
    ids.some((id) => !byID.has(id)) ||
    previous.some(
      (server, index) =>
        isLegacyFakeIPServer(server) && ids[index] !== server.id,
    ) ||
    ids.every((id, index) => id === previous[index].id)
  )
    return;
  serverOrderPending.value = true;
  servers.value = ids.map((id) => byID.get(id)!);
  ++loadRevision;
  try {
    servers.value = await saveOrder("servers", previous, ids);
  } catch (e: any) {
    servers.value = previous;
    show(translate("DNS Server 排序失败: {0}", e.message), "error");
    void load();
  } finally {
    serverOrderPending.value = false;
  }
}
async function moveRule(index: number, direction: -1 | 1) {
  if (ruleBusy.value) return;
  const target = index + direction;
  if (
    target < 0 ||
    target >= matchingRules.value.length ||
    isLegacyFakeIPRule(matchingRules.value[index]) ||
    isLegacyFakeIPRule(matchingRules.value[target])
  )
    return;
  const reordered = swapped(matchingRules.value, index, direction);
  if (!reordered) return;
  let nextRuleIndex = 0;
  const previous = rules.value;
  const next = previous.map((rule) =>
    hasLegacyOutboundCondition(rule) ? rule : reordered[nextRuleIndex++],
  );
  ruleOrderPending.value = true;
  rules.value = next;
  ++loadRevision;
  try {
    rules.value = await saveOrder(
      "rules",
      previous,
      next.map((item) => item.id),
    );
  } catch (e: any) {
    rules.value = previous;
    show(translate("DNS 规则排序失败: {0}", e.message), "error");
    void load();
  } finally {
    ruleOrderPending.value = false;
  }
}
function newRule() {
  ruleForm.value = {
    enabled: true,
    server: "",
    disable_cache: false,
    rewrite_ttl: 0,
    client_subnet: "",
    matches: [{ type: "domain_suffix", text: "" }],
  };
}
function editRule(r: Rule) {
  const matches = readMatches(r.conditions_json, r.rule_type);
  if (!matches) {
    show(translate("无法完整编辑此 DNS 规则，已保留原配置"), "error");
    return;
  }
  originalRule = r;
  ruleForm.value = { ...r, matches };
}
async function saveRule() {
  if (ruleBusy.value || !ruleForm.value) return;
  const f = ruleForm.value,
    c = writeMatches(f.matches),
    rewriteTTL = Number(f.rewrite_ttl || 0);
  if (!f.server) {
    show(translate("请选择 DNS Server"), "error");
    return;
  }
  if (!c) {
    show(translate("请检查匹配条件是否重复、缺少匹配值或格式错误"), "error");
    return;
  }
  if (!Number.isInteger(rewriteTTL) || rewriteTTL < 0) {
    show(translate("Rewrite TTL 必须是大于或等于 0 的整数"), "error");
    return;
  }
  ruleSaving.value = true;
  try {
    if (f.id) await requireCurrentDnsRow("rules", originalRule, load);
    await request(f.id ? `/api/v1/dns/rules/${f.id}` : "/api/v1/dns/rules", {
      method: f.id ? "PUT" : "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        enabled: f.enabled,
        priority: f.priority || 0,
        rule_type: "default",
        conditions: c,
        server: f.server,
        disable_cache: f.disable_cache,
        rewrite_ttl: rewriteTTL,
        client_subnet: f.client_subnet,
      }),
    });
    show(f.id ? translate("DNS 规则已更新") : translate("DNS 规则已添加"));
    ruleForm.value = null;
    await load();
  } catch (e: any) {
    show(translate("保存失败: {0}", e.message), "error");
  } finally {
    ruleSaving.value = false;
  }
}
function removeRule(r: Rule) {
  if (deletingBusy.value) return;
  deletingRule.value = r;
}
async function confirmRemoveRule() {
  const r = deletingRule.value;
  if (!r || deletingBusy.value) return;
  deletingBusy.value = true;
  deletingRule.value = null;
  try {
    await requireCurrentDnsRow("rules", r, load);
    await request(`/api/v1/dns/rules/${r.id}`, { method: "DELETE" });
    show(translate("DNS 规则已删除"));
    await load();
  } catch (e: any) {
    show(translate("删除失败: {0}", e.message), "error");
  } finally {
    deletingBusy.value = false;
  }
}
async function toggleRule(r: Rule) {
  if (ruleBusy.value) return;
  ruleSaving.value = true;
  try {
    const conditions = readDnsObject(r.conditions_json);
    if (!conditions)
      throw new Error(translate("无法完整编辑此 DNS 规则，已保留原配置"));
    await requireCurrentDnsRow("rules", r, load);
    await request(`/api/v1/dns/rules/${r.id}`, {
      method: "PUT",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        ...r,
        enabled: !r.enabled,
        conditions,
      }),
    });
    await load();
  } catch (e: any) {
    show(translate("状态更新失败: {0}", e.message), "error");
  } finally {
    ruleSaving.value = false;
  }
}
onMounted(load);
</script>
<template>
  <div class="space-y-4">
    <PageHeader :title="translate('DNS 管理')" />
    <Toast :message="message" :type="messageType" @dismiss="message = ''" />
    <div v-if="loading" class="py-20 text-center">
      {{ translate("加载中...") }}
    </div>
    <div
      v-if="!loading && globalError"
      role="alert"
      class="flex flex-wrap items-center gap-2 text-sm text-[var(--color-error)]"
    >
      <span class="min-w-0 break-words">{{ globalError }}</span>
      <button
        class="aw-action-button aw-action-neutral"
        @click="saved ? (confirmReload = true) : load(true)"
      >
        {{ translate("重新加载") }}
      </button>
    </div>
    <template v-if="!loading && saved">
      <div class="grid gap-4 lg:grid-cols-2">
        <DNSGlobalSettingsCard
          v-model="global"
          :servers="servers"
          :strategies="strategies"
          :busy="globalSaving || !!globalError"
          @save="saveGlobal('global')"
        />
        <DNSModeCard
          v-model="mode"
          :final-server="saved?.final ?? defaults.final"
          :rules="rules"
          :servers="servers"
          :busy="globalSaving"
          :save-blocked="!!globalError"
          @save="saveGlobal('mode')"
          @changed="load()"
          @notify="show"
        />
      </div>
      <section
        v-spotlight
        class="rounded-xl border border-[var(--border-default)] bg-[var(--bg-surface)] p-3.5 sm:p-5"
      >
        <header
          class="flex flex-wrap items-center justify-between gap-2.5 sm:gap-3"
        >
          <h3 class="font-semibold">{{ translate("DNS 服务器") }}</h3>
          <div class="flex w-full flex-wrap items-center gap-2 sm:w-auto">
            <select
              v-model.number="preset"
              :aria-label="mobilePickerLabel('内置 DNS 服务器')"
              class="w-full min-w-0 sm:w-auto"
            >
              <option v-for="(x, i) in presets" :value="i">
                {{ x[0] }}
              </option>
            </select>
            <button
              class="aw-action-button aw-action-neutral"
              :disabled="serverBusy"
              @click="addPreset"
            >
              {{ translate("加入内置 Server") }}
            </button>
            <button
              class="aw-action-button aw-action-neutral"
              :disabled="serverBusy"
              @click="newServer"
            >
              <Plus :size="13" />{{ translate("新增 Server") }}
            </button>
          </div>
        </header>
        <div
          class="aw-data-table-wrap aw-mobile-table-wrap mt-3 sm:mt-4"
          :aria-busy="serverOrderPending"
        >
          <table
            class="aw-data-table aw-fold-table aw-with-lead aw-with-metric min-w-[760px]"
          >
            <thead>
              <tr>
                <th class="aw-mobile-sort">{{ translate("排序") }}</th>
                <th class="aw-mobile-name">Tag</th>
                <th class="aw-mobile-metric">{{ translate("类型") }}</th>
                <th>{{ translate("地址") }}</th>
                <th>Detour</th>
                <th class="aw-mobile-status">{{ translate("状态") }}</th>
                <th>{{ translate("操作") }}</th>
              </tr>
            </thead>
            <tbody :ref="setServerTableBody">
              <tr v-if="!servers.length && !mode.fakeip_enabled">
                <td colspan="7" class="py-10 text-center">
                  {{ translate("暂无 DNS 服务器") }}
                </td>
              </tr>
              <CompactRow
                v-for="s in displayServers"
                :key="s.id"
                :label="s.tag"
                :data-sort-id="s.id"
                :class="{ 'aw-sort-placeholder': draggingServerID === s.id }"
              >
                <td :data-label="translate('排序')" class="aw-mobile-sort">
                  <button
                    v-if="!isLegacyFakeIPServer(s)"
                    type="button"
                    class="aw-action-button aw-action-neutral !h-7 !w-7 touch-none select-none !px-0 cursor-grab active:cursor-grabbing"
                    :disabled="serverBusy"
                    :title="translate('上下拖动排序，也可使用方向键')"
                    :aria-label="translate('调整 {0} 的顺序', s.tag)"
                    @pointerdown="startServerSort($event, s)"
                    @keydown="serverSortKeydown($event, s)"
                    @dragstart.prevent
                  >
                    <GripVertical :size="15" />
                  </button>
                  <span
                    v-else
                    role="img"
                    class="flex h-7 w-7 shrink-0 items-center justify-center rounded-full border border-[var(--border-light)] text-[var(--text-tertiary)]"
                    :aria-label="translate('旧版 FakeIP 不参与排序')"
                    :title="translate('旧版 FakeIP 不参与排序')"
                  >
                    <LockKeyhole :size="13" aria-hidden="true" />
                  </span>
                </td>
                <td
                  data-label="Tag"
                  class="aw-mobile-name font-medium text-[var(--text-primary)]"
                >
                  {{ s.tag }}
                  <small
                    v-if="isLegacyFakeIPServer(s)"
                    class="ml-2 rounded-full bg-[var(--button-secondary-bg)] px-2 py-0.5 text-[10px] text-[var(--text-secondary)]"
                    >{{ translate("旧版") }}</small
                  >
                </td>
                <td :data-label="translate('类型')" class="aw-mobile-metric">
                  {{ s.server_type }}
                </td>
                <td
                  :data-label="translate('地址')"
                  class="max-w-[420px] truncate"
                  :title="s.address"
                >
                  {{ s.address }}
                </td>
                <td data-label="Detour">
                  {{ s.detour || "-" }}
                </td>
                <td :data-label="translate('状态')" class="aw-mobile-status">
                  <span
                    v-if="isLegacyFakeIPServer(s)"
                    class="text-xs text-[var(--color-warning)]"
                    >{{ translate("不参与生成") }}</span
                  >
                  <button
                    v-else
                    class="aw-action-button"
                    :class="
                      s.enabled ? 'aw-action-success' : 'aw-action-neutral'
                    "
                    :disabled="serverBusy"
                    @click="toggleServer(s)"
                  >
                    {{ s.enabled ? translate("启用") : translate("停用") }}
                  </button>
                </td>
                <td class="aw-mobile-actions">
                  <div class="flex gap-2">
                    <button
                      v-if="!isLegacyFakeIPServer(s)"
                      class="aw-action-button aw-action-neutral"
                      :disabled="serverBusy"
                      @click="editServer(s)"
                    >
                      {{ translate("编辑") }}</button
                    ><button
                      class="aw-action-button aw-action-danger"
                      :disabled="serverBusy"
                      @click="removeServer(s)"
                    >
                      <Trash2 :size="13" />{{ translate("删除") }}
                    </button>
                  </div>
                </td>
              </CompactRow>
              <CompactRow v-if="mode.fakeip_enabled" label="FakeIP">
                <td :data-label="translate('排序')" class="aw-mobile-sort">
                  <span
                    role="img"
                    class="flex h-7 w-7 shrink-0 items-center justify-center rounded-full border border-[var(--border-light)] text-[var(--text-tertiary)]"
                    :aria-label="translate('系统 FakeIP 固定在末位')"
                    :title="translate('系统 FakeIP 固定在末位')"
                  >
                    <LockKeyhole :size="13" aria-hidden="true" />
                  </span>
                </td>
                <td
                  data-label="Tag"
                  class="aw-mobile-name font-medium text-[var(--text-primary)]"
                >
                  fakeip
                  <small
                    class="ml-2 rounded-full bg-[var(--button-primary-bg)] px-2 py-0.5 text-[10px] text-[var(--button-primary-text)]"
                    >{{ translate("系统") }}</small
                  >
                </td>
                <td :data-label="translate('类型')" class="aw-mobile-metric">
                  fakeip
                </td>
                <td
                  :data-label="translate('地址')"
                  class="max-w-[420px] truncate"
                  :title="`${mode.fakeip_inet4_range} / ${mode.fakeip_inet6_range}`"
                >
                  {{ mode.fakeip_inet4_range }} /
                  {{ mode.fakeip_inet6_range }}
                </td>
                <td data-label="Detour">-</td>
                <td :data-label="translate('状态')" class="aw-mobile-status">
                  <span class="text-xs text-[var(--color-success)]">{{
                    translate("按模式启用")
                  }}</span>
                </td>
                <td
                  class="aw-mobile-actions text-xs text-[var(--text-tertiary)]"
                >
                  {{ translate("只读") }}
                </td>
              </CompactRow>
            </tbody>
          </table>
        </div>
      </section>
      <DNSHostsCard @notify="show" />
      <section
        v-spotlight
        class="rounded-xl border border-[var(--border-default)] bg-[var(--bg-surface)] p-3.5 sm:p-5"
      >
        <header
          class="flex flex-wrap items-center justify-between gap-2.5 sm:gap-3"
        >
          <div>
            <h3 class="font-semibold">{{ translate("DNS 规则") }}</h3>
            <p class="mt-1 text-xs text-[var(--text-tertiary)]">
              {{
                translate(
                  "从上到下匹配，适合配置国内、局域网等需要真实 IP 的例外；FakeIP 系统兜底规则始终位于这些显式规则之后。",
                )
              }}
            </p>
          </div>
          <button
            class="aw-action-button aw-action-neutral"
            :disabled="ruleBusy"
            @click="newRule"
          >
            <Plus :size="13" />{{ translate("新增规则") }}
          </button>
        </header>
        <div class="aw-data-table-wrap aw-mobile-table-wrap mt-3 sm:mt-4">
          <table
            class="aw-data-table aw-fold-table aw-with-lead aw-rule-order min-w-[760px]"
          >
            <thead>
              <tr>
                <th class="aw-mobile-sort">{{ translate("排序") }}</th>
                <th class="aw-mobile-name">{{ translate("匹配条件") }}</th>
                <th>{{ translate("DNS 服务器") }}</th>
                <th>{{ translate("禁用缓存") }}</th>
                <th class="aw-mobile-status">{{ translate("状态") }}</th>
                <th>{{ translate("操作") }}</th>
              </tr>
            </thead>
            <tbody>
              <tr v-if="!matchingRules.length && !mode.fakeip_enabled">
                <td colspan="6" class="py-10 text-center">
                  {{ translate("暂无 DNS 规则") }}
                </td>
              </tr>
              <CompactRow
                v-for="(r, i) in matchingRules"
                :key="r.id"
                :label="conditionText(r)"
              >
                <td :data-label="translate('排序')" class="aw-mobile-sort">
                  <OrderButtons
                    :up-disabled="
                      ruleBusy ||
                      i === 0 ||
                      isLegacyFakeIPRule(r) ||
                      isLegacyFakeIPRule(matchingRules[i - 1])
                    "
                    :down-disabled="
                      ruleBusy ||
                      i === matchingRules.length - 1 ||
                      isLegacyFakeIPRule(r) ||
                      isLegacyFakeIPRule(matchingRules[i + 1])
                    "
                    @up="moveRule(i, -1)"
                    @down="moveRule(i, 1)"
                  />
                </td>
                <td
                  :data-label="translate('匹配条件')"
                  class="aw-mobile-name max-w-[520px] truncate"
                  :title="conditionText(r)"
                >
                  {{ conditionText(r) }}
                  <small class="aw-row-subtitle">{{ r.server }}</small>
                  <small
                    v-if="isLegacyFakeIPRule(r)"
                    class="ml-2 rounded-full bg-[var(--button-secondary-bg)] px-2 py-0.5 text-[10px] text-[var(--text-secondary)]"
                    >{{ translate("旧版") }}</small
                  >
                </td>
                <td :data-label="translate('DNS 服务器')">
                  {{ r.server }}
                </td>
                <td :data-label="translate('禁用缓存')">
                  {{ r.disable_cache ? translate("是") : translate("否") }}
                </td>
                <td :data-label="translate('状态')" class="aw-mobile-status">
                  <span
                    v-if="isLegacyFakeIPRule(r)"
                    class="text-xs text-[var(--color-warning)]"
                    >{{ translate("不参与生成") }}</span
                  >
                  <button
                    v-else
                    class="aw-action-button"
                    :class="
                      r.enabled ? 'aw-action-success' : 'aw-action-neutral'
                    "
                    :disabled="ruleBusy"
                    @click="toggleRule(r)"
                  >
                    {{ r.enabled ? translate("启用") : translate("停用") }}
                  </button>
                </td>
                <td class="aw-mobile-actions">
                  <div class="flex gap-2">
                    <button
                      v-if="!isLegacyFakeIPRule(r)"
                      class="aw-action-button aw-action-neutral"
                      :disabled="ruleBusy"
                      @click="editRule(r)"
                    >
                      {{ translate("编辑") }}</button
                    ><button
                      class="aw-action-button aw-action-danger"
                      :disabled="ruleBusy"
                      @click="removeRule(r)"
                    >
                      {{ translate("删除") }}
                    </button>
                  </div>
                </td>
              </CompactRow>
              <CompactRow v-if="mode.fakeip_enabled" label="FakeIP">
                <td :data-label="translate('排序')" class="aw-mobile-sort">
                  <span
                    class="rounded-full bg-[var(--button-primary-bg)] px-2 py-0.5 text-[10px] text-[var(--button-primary-text)]"
                    >{{ translate("系统") }}</span
                  >
                </td>
                <td
                  :data-label="translate('匹配条件')"
                  class="aw-mobile-name max-w-[520px] truncate"
                >
                  query_type: ["A", "AAAA"]
                </td>
                <td :data-label="translate('DNS 服务器')">fakeip</td>
                <td :data-label="translate('禁用缓存')">
                  {{ translate("否") }}
                </td>
                <td :data-label="translate('状态')" class="aw-mobile-status">
                  <span class="text-xs text-[var(--color-success)]">{{
                    translate("按模式启用")
                  }}</span>
                </td>
                <td
                  class="aw-mobile-actions text-xs text-[var(--text-tertiary)]"
                >
                  {{ translate("只读") }}
                </td>
              </CompactRow>
            </tbody>
          </table>
        </div>
      </section>
    </template>
    <DNSServerFormModal
      v-if="serverForm"
      :form="serverForm"
      :saving="serverSaving"
      :types="types"
      :strategies="strategies"
      :detours="detours"
      @close="serverForm = null"
      @save="saveServer"
    />
    <DNSRuleFormModal
      v-if="ruleForm"
      :form="ruleForm"
      :conditions="conditions"
      :servers="
        servers.filter(
          (server) => server.enabled && server.server_type !== 'fakeip',
        )
      "
      :saving="ruleSaving"
      @close="ruleForm = null"
      @save="saveRule"
    />
    <ConfirmDialog
      :open="confirmReload"
      :title="translate('重新加载')"
      :message="translate('重新加载会放弃当前未保存修改，确认继续？')"
      @cancel="confirmReload = false"
      @confirm="
        confirmReload = false;
        load(true);
      "
    />
    <ConfirmDialog
      :open="!!deletingServer"
      :title="translate('删除 DNS 服务器')"
      :message="
        translate(
          '确定删除 DNS 服务器 &quot;{0}&quot; 吗？',
          deletingServer?.tag || '',
        )
      "
      :confirm-text="translate('删除')"
      danger
      @confirm="confirmRemoveServer"
      @cancel="deletingServer = null"
    />
    <ConfirmDialog
      :open="!!deletingRule"
      :title="translate('删除 DNS 规则')"
      :message="translate('确定删除此 DNS 规则吗？')"
      :confirm-text="translate('删除')"
      danger
      @confirm="confirmRemoveRule"
      @cancel="deletingRule = null"
    />
  </div>
</template>
