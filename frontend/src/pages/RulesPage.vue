<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, onBeforeUnmount, onMounted, ref } from "vue";
import { FileJson2, Layers } from "lucide-vue-next";
import PageHeader from "@/components/layout/PageHeader.vue";
import Modal from "@/components/ui/Modal.vue";
import Toast from "@/components/ui/Toast.vue";
import ConfirmDialog from "@/components/ui/ConfirmDialog.vue";
import { useRealtimeSocket } from "@/composables/useRealtimeSocket";
import { api, request } from "@/services/api";
import { writeClipboardText } from "@/utils/clipboard";
import type {
  GeoAsset,
  GeoRuleSet,
  GeoAssetRequest,
  RouteRule,
  RouteRuleRequest,
  RouteRulePreviewResponse,
  RouteRuleSubscription,
  StrategyItem,
  WSEvent,
} from "@/services/types";
import GeoSetList from "./rules/GeoSetList.vue";
import {
  failedSet,
  pendingSet,
  geoSummary,
  setStatus,
} from "./rules/geoRuleSets";
import GeoDatabaseSection from "./rules/GeoDatabaseSection.vue";
import RuleListSection from "./rules/RuleListSection.vue";
import { isFixedRouteRule } from "./rules/useRuleSort";
import { sameRuleSnapshot } from "./rules/ruleSnapshot";
import { uniqueRuleValues } from "./rules/deviceRulePreview";
import { verifiedReorder } from "@/services/verifiedReorder";
import RouteRuleFormModal from "./rules/RouteRuleFormModal.vue";
import NewRuleStrategyModal from "./rules/NewRuleStrategyModal.vue";
import RouteRuleImportModal from "./rules/RouteRuleImportModal.vue";
import RuleSubscriptionActionsModal from "./rules/RuleSubscriptionActionsModal.vue";
import RuleSubscriptionFormModal from "./rules/RuleSubscriptionFormModal.vue";
import RuleSubscriptionSection from "./rules/RuleSubscriptionSection.vue";
import StrategyFormModal from "./collections/StrategyFormModal.vue";
import type {
  NodeGroup,
  StrategyCollectionRequest,
} from "./collections/collectionTypes";
const ruleStrategy = ref<StrategyItem | null>(null);
const strategyRule = ref<RouteRule | null>(null);
const strategyEnabled = ref(true);
const strategySaving = ref(false);
const strategyConnectivity = ref({ test_url: "", interval_seconds: 300 });
const strategyGroups = ref<NodeGroup[]>([]);
const strategyError = ref("");
const strategyLoadingId = ref<number | null>(null);
const ruleSaving = ref(false);
const newRuleDraft = ref<RouteRuleRequest | null>(null);
const ruleOrderSaving = ref(false);
const rules = ref<RouteRule[]>([]),
  subscriptions = ref<RouteRuleSubscription[]>([]),
  geoAssets = ref<GeoAsset[]>([]),
  loading = ref(true),
  loadError = ref(""),
  rulesReady = ref(false),
  subscriptionsReady = ref(false),
  geoReady = ref(false),
  message = ref(""),
  messageType = ref<"success" | "error">("success"),
  pending = ref<RouteRule | null>(null),
  detailRule = ref<RouteRule | null>(null),
  formOpen = ref(false),
  editing = ref<RouteRule | null>(null),
  name = ref(""),
  enabled = ref(true),
  ruleType = ref("domain_suffix"),
  valuesText = ref(""),
  directDomainsText = ref(""),
  outbound = ref("direct"),
  invert = ref(false),
  subEdit = ref<RouteRuleSubscription | null>(null),
  subFormOpen = ref(false),
  subSaving = ref(false),
  sub = ref({
    name: "",
    enabled: true,
    tag: "",
    url: "",
    format: "auto",
    use_proxy: false,
    sync_mode: "daily",
    sync_time: "04:00:00",
    sync_weekday: 0,
  }),
  generate = ref(true),
  referenceOutbound = ref("proxy"),
  actions = ref<RouteRuleSubscription | null>(null),
  preview = ref<RouteRulePreviewResponse | null>(null),
  content = ref<{ title: string; content: string } | null>(null),
  geoSyncing = ref(false),
  importOpen = ref(false),
  importCode = ref(""),
  importing = ref(false);
let poll: number | undefined;
let loadVersion = 0;
let previewVersion = 0;
const show = (s: string, t: "success" | "error" = "success") => {
    message.value = s;
    messageType.value = t;
  },
  values = computed(() => uniqueRuleValues(valuesText.value)),
  isGeoSyncing = computed(
    () =>
      geoSyncing.value ||
      geoAssets.value.some((x) => x.sync_status === "syncing"),
  ),
  isRuleSubscriptionSyncing = computed(() =>
    subscriptions.value.some((x) => x.sync_status === "syncing"),
  ),
  previewText = computed(
    () =>
      content.value?.content ||
      JSON.stringify(
        {
          final: preview.value?.final,
          rule_set: preview.value?.rule_sets,
          rules: preview.value?.rules,
        },
        null,
        2,
      ),
  );
const geoSets = computed(() =>
  geoAssets.value.flatMap((a) => a.rule_sets ?? []),
);
const readyGeoCount = computed(
  () => geoSets.value.filter((r) => r.status === "ready").length,
);
const watchedIds = ref(new Set<number>());
const watched = computed(() =>
  geoSets.value.filter((r) =>
    r.rule_ids?.some((id) => watchedIds.value.has(id)),
  ),
);
const failedGeo = computed(() => watched.value.find(failedSet));
const activeGeo = computed(() =>
  watched.value.find((r) => r.status === "syncing"),
);
const geoReadError = ref(false);
let geoVersion = 0,
  geoTimer: number | undefined,
  geoReading = false;
function watchRule(row: RouteRule) {
  if (!row.enabled || !["geoip", "geosite", "mixed"].includes(row.rule_type))
    return false;
  watchedIds.value.add(row.id);
  geoReadError.value = false;
  return true;
}
function acceptGeo(assets: GeoAsset[]) {
  geoReady.value = true;
  geoReadError.value = false;
  geoAssets.value = assets;
  if (
    watchedIds.value.size &&
    !watched.value.some((r) => pendingSet(r) || failedSet(r))
  ) {
    show(
      translate(
        watched.value.length ? "规则已保存 · Geo 分类已就绪" : "规则已保存",
      ),
    );
    watchedIds.value.clear();
  }
}
async function readGeo() {
  if (geoReading) return;
  geoReading = true;
  const version = ++geoVersion;
  try {
    const assets = await api.getGeoAssets();
    if (version === geoVersion) acceptGeo(assets);
  } catch {
    if (version === geoVersion) geoReadError.value = true;
  } finally {
    geoReading = false;
  }
}
function scheduleGeoRead() {
  if (geoTimer !== undefined) return;
  geoTimer = window.setTimeout(() => {
    geoTimer = undefined;
    if (geoReading) scheduleGeoRead();
    else void readGeo();
  }, 300);
}
async function refreshSet(set: GeoRuleSet) {
  const asset = geoAssets.value.find((a) =>
    a.rule_sets?.some((r) => r.tag === set.tag),
  );
  if (!asset || pendingSet(set)) return;
  try {
    await api.syncGeoAsset(asset.id, set.tag);
    scheduleGeoRead();
  } catch {
    show(translate("更新失败"), "error");
  }
}
async function load() {
  const version = ++loadVersion;
  const geoRequest = ++geoVersion;
  const [routeResult, subscriptionResult, geoResult] = await Promise.allSettled(
    [api.getRouteRules(), api.getRouteRuleSubscriptions(), api.getGeoAssets()],
  );
  if (version !== loadVersion) return;
  if (!ruleOrderSaving.value) {
    rulesReady.value = routeResult.status === "fulfilled";
    rules.value = routeResult.status === "fulfilled" ? routeResult.value : [];
  }
  subscriptionsReady.value = subscriptionResult.status === "fulfilled";
  subscriptions.value =
    subscriptionResult.status === "fulfilled" ? subscriptionResult.value : [];
  if (geoRequest === geoVersion) {
    if (geoResult.status === "fulfilled") acceptGeo(geoResult.value);
    else geoReadError.value = true;
  }
  const failure = [routeResult, subscriptionResult, geoResult].find(
    (r) => r.status === "rejected",
  );
  loadError.value =
    failure?.status === "rejected"
      ? translate(
          "规则加载失败: {0}",
          failure.reason?.message || translate("请求失败"),
        )
      : "";
  loading.value = false;
}
function resetRule() {
  editing.value = null;
  name.value = "";
  enabled.value = true;
  ruleType.value = "domain_suffix";
  valuesText.value = "";
  directDomainsText.value = "";
  outbound.value = "direct";
  invert.value = false;
}
function addRule(type = "domain_suffix") {
  resetRule();
  ruleType.value = type;
  if (type === "geosite") {
    name.value = translate("GeoSite 规则");
    outbound.value = "proxy";
  }
  if (type === "source_ip_cidr") outbound.value = "proxy";
  formOpen.value = true;
}
function isFinalStrategyRule(rule: RouteRule | null) {
  return (
    !!rule &&
    (rule.system_key === "global_direct" ||
      ["fallback", "final"].includes(rule.rule_type))
  );
}
function ruleDisplayName(rule: RouteRule) {
  return isFinalStrategyRule(rule) ? translate("最终策略") : rule.name;
}
function editRule(r: RouteRule) {
  editing.value = r;
  name.value = ruleDisplayName(r);
  enabled.value = r.enabled;
  ruleType.value = r.rule_type;
  valuesText.value = r.values.join("\n");
  directDomainsText.value = (r.direct_domains || []).join("\n");
  outbound.value = r.outbound;
  invert.value = r.invert;
  formOpen.value = true;
}
async function requireCurrentRule(expected: RouteRule) {
  const current = (await api.getRouteRules()) ?? [];
  if (
    !sameRuleSnapshot(
      expected,
      current.find((r) => r.id === expected.id),
    )
  ) {
    await load();
    throw new Error(
      translate("规则已更改或删除，操作已取消。请重新打开规则核对。"),
    );
  }
}
async function saveRule() {
  if (ruleSaving.value) return;
  if (!name.value.trim()) return show(translate("请填写规则名称"), "error");
  if (!isFinalStrategyRule(editing.value) && !values.value.length)
    return show(translate("请填写匹配值"), "error");
  ruleSaving.value = true;
  try {
    const isDevice = ruleType.value === "source_ip_cidr";
    const requestedEnabled = enabled.value;
    const body = {
      name: name.value,
      enabled:
        isDevice && editing.value?.rule_type !== "source_ip_cidr"
          ? false
          : enabled.value,
      priority: editing.value?.priority || 0,
      rule_type: ruleType.value,
      values: values.value,
      direct_domains: isDevice
        ? directDomainsText.value
            .split("\n")
            .map((value) => value.trim())
            .filter(Boolean)
        : [],
      outbound: outbound.value,
      invert: invert.value,
    };
    if (!editing.value && body.outbound === "proxy") {
      beginNewRuleStrategy({ ...body, enabled: requestedEnabled });
      return;
    }
    const existing = editing.value;
    if (existing) await requireCurrentRule(existing);
    const saved = existing
      ? await api.updateRouteRule(existing.id, body)
      : await api.createRouteRule(body);
    if (!watchRule(saved))
      show(
        isFinalStrategyRule(editing.value)
          ? translate("最终策略已更新，将自动应用")
          : editing.value
            ? translate("规则已更新，将自动应用")
            : translate("规则已添加，将自动应用"),
      );
    formOpen.value = false;
    resetRule();
    await load();
    if (isDevice) {
      show(translate("设备规则已保存，请核对固定出口。变更需确认后应用。"));
      await openRuleStrategy(saved, requestedEnabled);
    }
  } catch (e: any) {
    show(translate("规则保存失败: {0}", e.message), "error");
  } finally {
    ruleSaving.value = false;
  }
}
function beginNewRuleStrategy(body: RouteRuleRequest) {
  resetRule();
  name.value = body.name;
  enabled.value = body.enabled;
  ruleType.value = body.rule_type;
  valuesText.value = body.values.join("\n");
  directDomainsText.value = body.direct_domains?.join("\n") ?? "";
  outbound.value = body.outbound;
  invert.value = body.invert;
  newRuleDraft.value = body;
  formOpen.value = false;
}
function cancelNewRuleStrategy() {
  newRuleDraft.value = null;
  formOpen.value = true;
}
async function finishNewRule(saved: RouteRule) {
  newRuleDraft.value = null;
  resetRule();
  if (!watchRule(saved)) show(translate("规则与代理策略已保存，将自动应用"));
  await load();
}
async function openRuleStrategy(
  rule: RouteRule,
  requestedEnabled = rule.enabled,
) {
  if (strategyLoadingId.value !== null || strategySaving.value) return;
  strategyLoadingId.value = rule.id;
  strategyError.value = "";
  try {
    const [strategies, connectivity, groups] = await Promise.all([
      api.getRouteStrategies(),
      api.getConnectivitySettings(),
      rule.rule_type === "source_ip_cidr"
        ? Promise.resolve<NodeGroup[]>([])
        : request<NodeGroup[]>("/node-groups"),
    ]);
    const strategy = strategies.find(
      (item) => item.rule_id === rule.id && item.kind === "proxy",
    );
    if (!strategy) throw new Error(translate("未找到此规则的代理策略"));
    strategyRule.value = rule;
    strategyEnabled.value = requestedEnabled;
    strategyConnectivity.value = connectivity;
    strategyGroups.value = groups ?? [];
    ruleStrategy.value = strategy;
  } catch (e) {
    show(
      translate(
        "策略加载失败：{0}",
        e instanceof Error ? e.message : "请求失败",
      ),
      "error",
    );
  } finally {
    strategyLoadingId.value = null;
  }
}
function closeRuleStrategy() {
  ruleStrategy.value = null;
  strategyRule.value = null;
  strategyError.value = "";
}
async function saveRuleStrategy(payload: StrategyCollectionRequest) {
  if (!ruleStrategy.value || !strategyRule.value || strategySaving.value)
    return;
  strategySaving.value = true;
  strategyError.value = "";
  try {
    await requireCurrentRule(strategyRule.value);
    const current = ruleStrategy.value.collection;
    if (current) await api.updateProxyCollection(current.id, payload);
    else
      ruleStrategy.value.collection = await api.createProxyCollection(payload);
    if (strategyRule.value.enabled !== strategyEnabled.value) {
      await api.updateRouteRule(strategyRule.value.id, {
        ...strategyRule.value,
        enabled: strategyEnabled.value,
      });
    }
    closeRuleStrategy();
    show(translate("代理策略已保存，将自动应用"));
    await load();
  } catch (e) {
    strategyError.value = translate(
      "策略保存失败：{0}",
      e instanceof Error ? e.message : "请求失败",
    );
  } finally {
    strategySaving.value = false;
  }
}
async function toggleRule(r: RouteRule) {
  if (isFixedRouteRule(r) || ruleSaving.value || ruleOrderSaving.value) return;
  ruleSaving.value = true;
  try {
    await requireCurrentRule(r);
    const saved = await api.updateRouteRule(r.id, {
      name: r.name,
      enabled: !r.enabled,
      priority: r.priority,
      rule_type: r.rule_type,
      values: r.values,
      direct_domains: r.direct_domains,
      outbound: r.outbound,
      invert: r.invert,
    });
    watchRule(saved);
    await load();
  } catch (e: any) {
    show(translate("规则状态更新失败: {0}", e.message), "error");
  } finally {
    ruleSaving.value = false;
  }
}
async function removeRule() {
  const target = pending.value;
  if (!target || ruleSaving.value || ruleOrderSaving.value) return;
  pending.value = null;
  ruleSaving.value = true;
  try {
    await requireCurrentRule(target);
    await api.deleteRouteRule(target.id);
    show(translate("规则已删除，将自动应用"));
    await load();
  } catch (e: any) {
    show(translate("规则删除失败: {0}", e.message), "error");
  } finally {
    ruleSaving.value = false;
  }
}
async function reorderRules(ids: number[]) {
  if (ruleOrderSaving.value || ruleSaving.value) return;
  const previous = rules.value;
  const byID = new Map(previous.map((rule) => [rule.id, rule]));
  if (
    ids.length !== previous.length ||
    new Set(ids).size !== ids.length ||
    ids.some((id) => !byID.has(id)) ||
    previous.some(
      (rule, index) => isFixedRouteRule(rule) && ids[index] !== rule.id,
    ) ||
    ids.every((id, index) => id === previous[index].id)
  )
    return;
  ruleOrderSaving.value = true;
  rules.value = ids.map((id) => byID.get(id)!);
  ++loadVersion;
  try {
    rules.value = await verifiedReorder(
      previous,
      ids,
      api.getRouteRules,
      () => api.reorderRouteRules(ids),
      sameRuleSnapshot,
    );
    show(translate("规则顺序已保存"));
  } catch (e: any) {
    rules.value = previous;
    show(translate("规则排序失败: {0}", e.message), "error");
    void load();
  } finally {
    ruleOrderSaving.value = false;
  }
}
async function shareRules() {
  try {
    const result = await api.shareRouteRules();
    await writeClipboardText(result.code);
    show(translate("规则分享码已复制，共 {0} 条自定义规则", result.rule_count));
  } catch (e: any) {
    show(translate("规则分享失败: {0}", e.message), "error");
  }
}
function openImport() {
  importCode.value = "";
  importOpen.value = true;
}
async function importRules() {
  if (importing.value || !importCode.value.trim()) return;
  importing.value = true;
  try {
    const result = await api.importRouteRules(importCode.value);
    show(
      translate(
        "规则导入完成：新增 {0}，更新 {1}",
        result.created,
        result.updated,
      ),
    );
    importOpen.value = false;
    importCode.value = "";
    await load();
  } catch (e: any) {
    show(translate("规则导入失败: {0}", e.message), "error");
  } finally {
    importing.value = false;
  }
}
function resetSub() {
  subEdit.value = null;
  sub.value = {
    name: "",
    enabled: true,
    tag: "",
    url: "",
    format: "auto",
    use_proxy: false,
    sync_mode: "daily",
    sync_time: "04:00:00",
    sync_weekday: 0,
  };
  generate.value = true;
  referenceOutbound.value = "proxy";
}
function addSub() {
  ++previewVersion;
  resetSub();
  subFormOpen.value = true;
}
function closeSubForm() {
  subFormOpen.value = false;
  resetSub();
}
function editSub(x: RouteRuleSubscription) {
  actions.value = null;
  subEdit.value = x;
  sub.value = {
    name: x.name,
    enabled: x.enabled,
    tag: x.tag,
    url: x.url,
    format: x.format,
    use_proxy: x.use_proxy,
    sync_mode: x.sync_mode,
    sync_time: x.sync_time,
    sync_weekday: x.sync_weekday,
  };
  subFormOpen.value = true;
}
async function saveSub() {
  if (subSaving.value || !subFormOpen.value) return;
  subSaving.value = true;
  let created: RouteRuleSubscription | undefined;
  try {
    if (subEdit.value)
      await api.updateRouteRuleSubscription(subEdit.value.id, sub.value);
    else created = await api.createRouteRuleSubscription(sub.value);
    if (created && generate.value) {
      const body = referenceRule(created, referenceOutbound.value);
      if (body.outbound === "proxy") beginNewRuleStrategy(body);
      else await api.createRouteRule(body);
    }
    closeSubForm();
    show(created ? translate("规则订阅已添加") : translate("规则订阅已更新"));
  } catch (e: any) {
    if (created) {
      closeSubForm();
      actions.value = created;
      show(
        translate(
          "订阅已添加，引用规则创建失败。请在订阅操作中重新生成引用规则。",
        ),
        "error",
      );
    } else {
      show(translate("规则订阅保存失败: {0}", e.message), "error");
    }
  } finally {
    if (!subFormOpen.value) await load();
    subSaving.value = false;
  }
}
async function deleteSub(x: RouteRuleSubscription) {
  if (subSaving.value) return;
  subSaving.value = true;
  try {
    await api.deleteRouteRuleSubscription(x.id);
    actions.value = null;
    show(translate("规则订阅已删除"));
    await load();
  } catch (e: any) {
    show(translate("规则订阅删除失败: {0}", e.message), "error");
  } finally {
    subSaving.value = false;
  }
}
async function toggleSub(x: RouteRuleSubscription) {
  if (subSaving.value) return;
  subSaving.value = true;
  try {
    await api.updateRouteRuleSubscription(x.id, { ...x, enabled: !x.enabled });
    actions.value = null;
    await load();
  } catch (e: any) {
    show(translate("规则订阅状态更新失败: {0}", e.message), "error");
  } finally {
    subSaving.value = false;
  }
}
async function syncSub(x: RouteRuleSubscription) {
  if (subSaving.value) return;
  subSaving.value = true;
  try {
    await api.syncRouteRuleSubscription(x.id);
    actions.value = null;
    show(translate("{0} 已开始更新", x.name));
    await load();
  } catch (e: any) {
    show(translate("规则订阅更新失败: {0}", e.message), "error");
  } finally {
    subSaving.value = false;
  }
}
async function syncAll() {
  try {
    await api.syncAllRouteRuleSubscriptions();
    show(translate("规则订阅已开始全部更新"));
    await load();
  } catch (e: any) {
    show(translate("规则订阅批量更新失败: {0}", e.message), "error");
  }
}
function referenceRule(
  x: RouteRuleSubscription,
  outbound: string,
): RouteRuleRequest {
  return {
    name: x.name,
    enabled: x.enabled,
    priority: 0,
    rule_type: "rule_set",
    values: [x.tag],
    outbound,
    invert: false,
  };
}
async function createRef(x: RouteRuleSubscription, o: string) {
  if (subSaving.value) return;
  if (!rulesReady.value) return show(loadError.value, "error");
  if (
    rules.value.some(
      (r) =>
        r.rule_type === "rule_set" &&
        r.outbound === o &&
        r.values.includes(x.tag),
    )
  )
    return show(translate("引用规则已存在"), "error");
  const body = referenceRule(x, o);
  if (o === "proxy") {
    actions.value = null;
    beginNewRuleStrategy(body);
    return;
  }
  subSaving.value = true;
  try {
    await api.createRouteRule(body);
    actions.value = null;
    show(translate("引用规则已生成"));
    await load();
  } catch (e: any) {
    show(translate("引用规则创建失败: {0}", e.message), "error");
  } finally {
    subSaving.value = false;
  }
}
function manageSub(x: RouteRuleSubscription) {
  ++previewVersion;
  actions.value = x;
}
async function previewSub(x: RouteRuleSubscription) {
  const version = ++previewVersion;
  try {
    actions.value = null;
    const data = await api.getRouteRuleSubscriptionContent(x.id);
    if (version !== previewVersion) return;
    content.value = {
      title: translate("{0} 转换结果", x.name),
      content: JSON.stringify(data, null, 2),
    };
  } catch (e: any) {
    if (version !== previewVersion) return;
    show(translate("规则订阅预览失败: {0}", e.message), "error");
  }
}
async function openRulePreview() {
  const version = ++previewVersion;
  try {
    const data = await api.previewRouteRules();
    if (version === previewVersion) preview.value = data;
  } catch (e: any) {
    if (version !== previewVersion) return;
    show(translate("规则预览失败: {0}", e.message), "error");
  }
}
async function syncGeo(x?: GeoAsset) {
  geoSyncing.value = true;
  const targets = x ? [x] : geoAssets.value;
  targets.forEach((item) => {
    item.sync_status = "syncing";
    item.sync_progress = 0;
    item.sync_error = "";
  });
  try {
    x ? await api.syncGeoAsset(x.id) : await api.syncAllGeoAssets();
    show(translate("Geo 数据库已开始更新"));
    await load();
  } catch (e: any) {
    show(translate("Geo 数据库更新失败: {0}", e.message), "error");
  } finally {
    geoSyncing.value = false;
  }
}
useRealtimeSocket((event: WSEvent) => {
  const data: any = event.data;
  if (event.type === "geo.rules") {
    scheduleGeoRead();
    return;
  }
  if (event.type === "geo.sync") {
    const asset = geoAssets.value.find((item) => item.id === data.id);
    if (asset) {
      asset.sync_status = data.status ?? asset.sync_status;
      asset.sync_progress = data.progress ?? asset.sync_progress;
      asset.sync_error = data.error ?? "";
    }
    if (data.status === "failed") {
      show(
        translate("Geo 数据库更新失败: {0}", data.error || "请求失败"),
        "error",
      );
    }
  } else if (event.type === "route_rule_subscription.sync") {
    const subscription = subscriptions.value.find(
      (item) => item.id === data.id,
    );
    if (subscription) {
      subscription.sync_status = data.status ?? subscription.sync_status;
      subscription.sync_progress = data.progress ?? subscription.sync_progress;
      subscription.sync_error = data.error ?? "";
    }
    if (data.status === "failed") {
      show(
        translate("规则订阅更新失败: {0}", data.error || "请求失败"),
        "error",
      );
    } else if (data.status === "updated") {
      void load();
    }
  } else if (event.type === "geo.sync_all" && data.status === "completed") {
    void load();
    if (data.failed)
      show(translate("Geo 数据库更新完成，{0} 项失败", data.failed), "error");
  }
});
async function updateGeo(x: GeoAsset, b: GeoAssetRequest) {
  try {
    await api.updateGeoAsset(x.id, b);
    show(
      translate(
        "{0} 自动更新设置已保存",
        b.apply_to_all ? "GeoIP + GeoSite" : x.name,
      ),
    );
    await load();
  } catch (e: any) {
    show(translate("Geo 自动更新设置保存失败: {0}", e.message), "error");
  }
}
onMounted(() => {
  load();
  poll = window.setInterval(() => {
    if (isGeoSyncing.value || isRuleSubscriptionSyncing.value) load();
    else if (
      !geoReadError.value &&
      (geoSets.value.some(pendingSet) ||
        (watchedIds.value.size && !failedGeo.value))
    )
      void readGeo();
  }, 2000);
});
onBeforeUnmount(() => {
  clearInterval(poll);
  clearTimeout(geoTimer);
  geoVersion++;
  loadVersion++;
});
</script>
<template>
  <div class="space-y-4">
    <PageHeader :title="translate('规则管理')" />
    <Toast :message="message" :type="messageType" @dismiss="message = ''" />
    <Teleport to="body">
      <div
        v-if="watchedIds.size"
        role="status"
        class="fixed inset-x-4 bottom-20 z-50 mx-auto flex max-w-xl items-center gap-3 overflow-hidden rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-surface)] px-4 py-3 text-sm text-[var(--text-primary)] shadow-lg"
      >
        <div class="min-w-0 flex-1">
          <strong>{{ translate("规则已保存") }}</strong>
          <div
            class="break-all text-xs"
            :class="
              failedGeo || geoReadError
                ? 'text-[var(--color-error)]'
                : 'text-[var(--text-secondary)]'
            "
          >
            {{
              geoReadError
                ? translate("无法读取 Geo 进度")
                : failedGeo
                  ? failedGeo.tag + " · " + setStatus(failedGeo)
                  : watched.length
                    ? (activeGeo?.tag || "Geo") + " · " + geoSummary(watched)
                    : translate("正在准备 Geo 分类")
            }}
          </div>
        </div>
        <button
          v-if="failedGeo || geoReadError"
          class="aw-action-button aw-action-neutral"
          @click="geoReadError ? readGeo() : refreshSet(failedGeo!)"
        >
          {{ translate("重试") }}
        </button>
        <button
          class="aw-action-button aw-action-neutral"
          @click="watchedIds.clear()"
        >
          {{ translate("关闭") }}
        </button>
        <progress
          v-if="!failedGeo && !geoReadError"
          class="absolute inset-x-0 bottom-0 h-1 w-full"
          max="100"
          :value="
            (activeGeo?.progress ?? -1) >= 0 ? activeGeo?.progress : undefined
          "
        />
      </div>
    </Teleport>
    <div v-if="loading" class="py-20 text-center">
      {{ translate("加载中...") }}
    </div>
    <template v-else>
      <div
        v-if="loadError"
        role="alert"
        class="flex flex-wrap items-center gap-2 text-sm text-[var(--color-error)]"
      >
        <span class="min-w-0 break-words">{{ loadError }}</span>
        <button class="aw-action-button aw-action-neutral" @click="load">
          {{ translate("重新加载") }}
        </button>
      </div>
      <GeoDatabaseSection
        v-if="geoReady"
        :geo-assets="geoAssets"
        :syncing="isGeoSyncing"
        @sync-all="syncGeo()"
        @sync-one="syncGeo"
        @update="updateGeo" />
      <RuleListSection
        :geo-sets="geoSets"
        v-if="rulesReady"
        :rules="rules"
        :subscriptions="subscriptions"
        :sorting="ruleOrderSaving"
        :saving="ruleSaving"
        :strategy-loading-id="strategyLoadingId"
        @refresh="load"
        @add-geo="addRule('geosite')"
        @add-device="addRule('source_ip_cidr')"
        @add="addRule()"
        @preview="openRulePreview"
        @share="shareRules"
        @import="openImport"
        @reorder="reorderRules"
        @toggle="toggleRule"
        @edit="editRule"
        @edit-strategy="openRuleStrategy"
        @remove="pending = $event"
        @detail="detailRule = $event" />
      <section
        v-if="geoSets.length"
        class="space-y-4 rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5"
      >
        <div class="flex items-center justify-between gap-2">
          <h3 class="flex items-center gap-2 font-semibold">
            <Layers :size="17" />{{ translate("已用 Geo 分类") }}
          </h3>
          <span
            v-if="!geoReadError"
            class="text-xs text-[var(--text-secondary)]"
          >
            {{ translate("已就绪") }} {{ readyGeoCount }}/{{ geoSets.length }}
          </span>
        </div>
        <div
          v-if="geoReadError"
          class="flex items-center justify-between gap-2 text-[var(--color-error)]"
        >
          {{ translate("无法读取 Geo 进度") }}
          <button class="aw-action-button aw-action-neutral" @click="readGeo">
            {{ translate("重试") }}
          </button>
        </div>
        <GeoSetList
          v-else
          :sets="geoSets"
          :rules="rules"
          @refresh="refreshSet"
        />
      </section>
      <RuleSubscriptionSection
        v-if="subscriptionsReady"
        :subscriptions="subscriptions"
        :syncing="isRuleSubscriptionSyncing"
        @add="addSub"
        @sync-all="syncAll"
        @manage="manageSub" /></template
    ><RouteRuleFormModal
      v-if="formOpen"
      :editing="editing"
      v-model:name="name"
      v-model:enabled="enabled"
      v-model:rule-type="ruleType"
      v-model:values-text="valuesText"
      v-model:direct-domains-text="directDomainsText"
      v-model:outbound="outbound"
      v-model:invert="invert"
      :saving="ruleSaving"
      :subscriptions="subscriptions"
      @close="
        formOpen = false;
        resetRule();
      "
      @save="saveRule"
    />
    <NewRuleStrategyModal
      v-if="newRuleDraft"
      :rule="newRuleDraft"
      @close="cancelNewRuleStrategy"
      @saved="finishNewRule"
    />
    <StrategyFormModal
      v-if="ruleStrategy"
      :key="ruleStrategy.rule_id"
      :strategy="ruleStrategy"
      :groups="strategyGroups"
      :connectivity="strategyConnectivity"
      :saving="strategySaving"
      :save-error="strategyError"
      @close="closeRuleStrategy"
      @save="saveRuleStrategy"
      @error="strategyError = $event"
    />
    <RouteRuleImportModal
      :open="importOpen"
      :code="importCode"
      :importing="importing"
      @close="importOpen = false"
      @update:code="importCode = $event"
      @import="importRules"
    /><RuleSubscriptionActionsModal
      v-if="actions"
      :item="actions"
      :saving="subSaving"
      @close="actions = null"
      @create-rule="createRef"
      @preview="previewSub"
      @sync="syncSub"
      @toggle="toggleSub"
      @edit="editSub"
      @remove="deleteSub"
    /><RuleSubscriptionFormModal
      v-if="subFormOpen"
      :saving="subSaving"
      :editing="!!subEdit"
      v-model:form="sub"
      v-model:generate="generate"
      v-model:reference-outbound="referenceOutbound"
      @close="closeSubForm"
      @save="saveSub"
    />
    <Modal
      :open="!!detailRule"
      :title="
        detailRule
          ? translate('规则详情：{0}', ruleDisplayName(detailRule))
          : translate('规则详情')
      "
      size="lg"
      @close="detailRule = null"
    >
      <div v-if="detailRule" class="grid gap-4 text-sm md:grid-cols-2">
        <GeoSetList
          class="md:col-span-2"
          v-if="geoSets.some((r) => r.rule_ids?.includes(detailRule!.id))"
          :sets="geoSets.filter((r) => r.rule_ids?.includes(detailRule!.id))"
          @refresh="refreshSet"
        />
        <div class="rounded-lg bg-[var(--bg-base)] p-3">
          <span class="text-[var(--text-tertiary)]">{{
            translate("类型")
          }}</span>
          <p class="mt-1 font-mono">
            {{
              isFinalStrategyRule(detailRule)
                ? translate("最终规则")
                : detailRule.rule_type
            }}
          </p>
        </div>
        <div class="rounded-lg bg-[var(--bg-base)] p-3">
          <span class="text-[var(--text-tertiary)]">{{
            translate("命中后动作")
          }}</span>
          <p class="mt-1 font-mono">{{ detailRule.outbound }}</p>
        </div>
        <div class="rounded-lg bg-[var(--bg-base)] p-3">
          <span class="text-[var(--text-tertiary)]">{{
            translate("状态")
          }}</span>
          <p class="mt-1">
            {{ detailRule.enabled ? translate("启用") : translate("停用") }}
          </p>
        </div>
        <div class="rounded-lg bg-[var(--bg-base)] p-3">
          <span class="text-[var(--text-tertiary)]">{{
            translate("排序 / 反向")
          }}</span>
          <p class="mt-1">
            {{ detailRule.priority }} /
            {{ detailRule.invert ? translate("是") : translate("否") }}
          </p>
        </div>
        <div
          class="rounded-lg border border-[var(--border-default)] bg-[var(--bg-base)] p-3 md:col-span-2"
        >
          <span class="text-[var(--text-tertiary)]">{{
            translate("匹配值")
          }}</span>
          <pre
            class="mt-2 max-h-[50vh] overflow-auto whitespace-pre-wrap break-all font-mono text-xs leading-5 text-[var(--text-primary)]"
            >{{
              isFinalStrategyRule(detailRule)
                ? translate("未匹配流量")
                : detailRule.values.join("\n") || "-"
            }}</pre>
        </div>
      </div>
    </Modal>
    <Modal
      :open="!!(preview || content)"
      :title="content?.title || translate('规则 JSON 预览')"
      size="lg"
      @close="
        preview = null;
        content = null;
      "
    >
      <template #title>
        <span class="flex items-center gap-2">
          <FileJson2 :size="18" />{{
            content?.title || translate("规则 JSON 预览")
          }}
        </span>
      </template>
      <textarea
        :value="previewText"
        readonly
        rows="22"
        class="min-h-[480px] w-full resize-none font-mono text-xs leading-5"
        spellcheck="false"
      />
    </Modal>
    <ConfirmDialog
      :open="!!pending"
      :title="translate('删除规则')"
      :message="
        pending ? translate('确定要删除规则「{0}」吗？', pending.name) : ''
      "
      danger
      @confirm="removeRule"
      @cancel="pending = null"
    />
  </div>
</template>

<style scoped>
/* Spotlight sections form independent stacking contexts on compact screens. */
:deep(
  section:has(button[aria-controls="rule-list-actions"][aria-expanded="true"])
),
:deep(section:has(button[aria-controls^="geo-"][aria-expanded="true"])),
:deep(article:has(button[aria-controls^="geo-"][aria-expanded="true"])) {
  position: relative;
  z-index: 30;
}
</style>
