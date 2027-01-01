<script setup lang="ts">
import CompactRow from "@/components/ui/CompactRow.vue";
import { translate } from "@/services/i18n";
import {
  Edit3,
  Eye,
  GripVertical,
  LockKeyhole,
  Plus,
  RefreshCw,
  Settings2,
  Share2,
  Trash2,
  Upload,
} from "lucide-vue-next";
import AdaptiveActionBar from "@/components/ui/AdaptiveActionBar.vue";
import { vSpotlight } from "@/directives/spotlight";
import FlagText from "@/components/ui/FlagText.vue";
import type {
  GeoRuleSet,
  RouteRule,
  RouteRuleSubscription,
} from "@/services/types";
import { pendingSet } from "./geoRuleSets";
import { splitDeviceRuleValues } from "./deviceRulePreview";
import { useRuleSort } from "./useRuleSort";
const props = defineProps<{
  geoSets: GeoRuleSet[];
  rules: RouteRule[];
  subscriptions: RouteRuleSubscription[];
  sorting: boolean;
  saving: boolean;
  strategyLoadingId: number | null;
}>();
const emit = defineEmits<{
  refresh: [];
  addGeo: [];
  addDevice: [];
  add: [];
  preview: [];
  share: [];
  import: [];
  reorder: [number[]];
  toggle: [RouteRule];
  edit: [RouteRule];
  editStrategy: [RouteRule];
  remove: [RouteRule];
  detail: [RouteRule];
}>();
const { tableBody, displayRules, draggingId, start, keydown } = useRuleSort(
  () => props.rules,
  () => props.sorting || props.saving,
  (ids) => emit("reorder", ids),
);

function setTableBody(element: unknown) {
  tableBody.value = element instanceof HTMLTableSectionElement ? element : null;
}

function isAdBlock(rule: RouteRule) {
  return (
    rule.system_key === "ad_block" ||
    (rule.is_system && rule.name === "广告拦截")
  );
}

function isFinalStrategy(rule: RouteRule) {
  return (
    rule.system_key === "global_direct" ||
    ["fallback", "final"].includes(rule.rule_type) ||
    (rule.is_system &&
      [translate("全球直连"), translate("最终策略")].includes(rule.name))
  );
}

function typeLabel(rule: RouteRule) {
  if (rule.rule_type === "source_ip_cidr") {
    const { macAddresses, ipCidrs } = splitDeviceRuleValues(rule.values);
    const identity = [
      ...(macAddresses.length ? ["MAC"] : []),
      ...(ipCidrs.length ? ["IP/CIDR"] : []),
    ].join(translate(" 或 "));
    return translate("设备{0} · DNS 跟随", identity ? ` ${identity}` : "");
  }
  return isFinalStrategy(rule) ? translate("最终规则") : rule.rule_type;
}

function valueLabel(rule: RouteRule) {
  if (isFinalStrategy(rule)) return translate("未匹配流量");
  const values = rule.values.join(", ") || translate("无匹配值");
  if (rule.rule_type !== "source_ip_cidr") return values;
  const { macAddresses, ipCidrs } = splitDeviceRuleValues(rule.values);
  const identity = [
    ...(macAddresses.length ? [`MAC: ${macAddresses.join(", ")}`] : []),
    ...(ipCidrs.length ? [`IP/CIDR: ${ipCidrs.join(", ")}`] : []),
  ].join(translate(" 或 "));
  return [
    identity
      ? translate("{0}（任一命中）", identity)
      : translate("无设备匹配值"),
    ...(rule.direct_domains?.length
      ? [
          translate(
            "直连还需命中域名白名单（{0} 项）",
            rule.direct_domains.length,
          ),
        ]
      : []),
  ].join(" · ");
}

function geoState(r: RouteRule) {
  if (!r.enabled) return "";
  const sets = props.geoSets.filter((s) => s.rule_ids?.includes(r.id));
  return sets.some((s) => s.status === "failed")
    ? translate("异常")
    : sets.some((s) => s.status === "stale")
      ? translate("旧版")
      : sets.some(pendingSet)
        ? translate("准备中")
        : "";
}
function statusToggleTitle(rule: RouteRule) {
  if (isAdBlock(rule)) return translate("系统广告拦截规则为只读，不能切换状态");
  if (isFinalStrategy(rule))
    return translate("最终策略必须保持启用，仅允许编辑出站");
  return "";
}

const actionLabels: Record<string, string> = {
  direct: translate("直连 direct"),
  proxy: translate("策略 proxy"),
  bypass: translate("内核绕过 bypass"),
  block: translate("阻断 block"),
};

function actionLabel(rule: RouteRule) {
  if (isFinalStrategy(rule)) return rule.outbound;
  return actionLabels[rule.outbound] || rule.outbound;
}
</script>
<template>
  <section
    v-spotlight
    class="rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5"
  >
    <AdaptiveActionBar id="rule-list-actions" :label="translate('规则操作')">
      <template #title>
        <h2 class="font-semibold">{{ translate("代理路由与设备规则") }}</h2>
      </template>
      <button
        class="aw-action-button aw-action-neutral"
        @click="$emit('addDevice')"
      >
        <Plus :size="13" />{{ translate("设备规则") }}
      </button>
      <button
        class="aw-action-button aw-action-neutral"
        @click="$emit('preview')"
      >
        <Eye :size="13" />{{ translate("预览") }}
      </button>
      <button
        class="aw-action-button aw-action-neutral"
        @click="$emit('share')"
      >
        <Share2 :size="13" />{{ translate("分享") }}
      </button>
      <button
        class="aw-action-button aw-action-neutral"
        @click="$emit('import')"
      >
        <Upload :size="13" />{{ translate("导入") }}
      </button>
      <button
        class="aw-action-button aw-action-neutral"
        @click="$emit('addGeo')"
      >
        <Plus :size="13" />{{ translate("GEO 规则") }}
      </button>
      <button class="aw-action-button aw-action-neutral" @click="$emit('add')">
        <Plus :size="13" />{{ translate("自定义规则") }}
      </button>
      <button
        class="aw-action-button aw-action-neutral"
        @click="$emit('refresh')"
      >
        <RefreshCw :size="13" />{{ translate("刷新") }}
      </button>
    </AdaptiveActionBar>
    <p
      v-if="sorting"
      role="status"
      class="mt-2 text-xs text-[var(--text-secondary)]"
    >
      {{ translate("正在保存排序…") }}
    </p>
    <div
      class="rule-list-wrap aw-data-table-wrap aw-mobile-table-wrap mt-4"
      :aria-busy="sorting || saving"
    >
      <table
        class="rule-list-table aw-data-table aw-fold-table aw-with-lead aw-with-metric sm:min-w-[1040px] sm:table-fixed"
      >
        <colgroup class="rule-list-columns">
          <col class="w-24" />
          <col class="w-44" />
          <col class="w-36" />
          <col class="w-72" />
          <col class="w-32" />
          <col class="w-20" />
          <col class="w-72" />
        </colgroup>
        <thead class="rule-list-head">
          <tr>
            <th class="aw-mobile-sort">{{ translate("排序") }}</th>
            <th class="aw-mobile-name">{{ translate("名称") }}</th>
            <th>{{ translate("类型") }}</th>
            <th>{{ translate("匹配值") }}</th>
            <th class="aw-mobile-metric">
              <span class="sm:hidden">{{ translate("动作") }}</span
              ><span class="hidden sm:inline">{{
                translate("命中后动作")
              }}</span>
            </th>
            <th class="aw-mobile-status">{{ translate("状态") }}</th>
            <th>{{ translate("操作") }}</th>
          </tr>
        </thead>
        <tbody :ref="setTableBody" class="rule-list-body">
          <tr v-if="!rules.length" class="rule-empty-row">
            <td colspan="7" class="py-8 text-center">
              {{ translate("暂无路由规则") }}
            </td>
          </tr>
          <CompactRow
            v-for="(r, i) in displayRules"
            :key="r.id"
            :label="isFinalStrategy(r) ? translate('最终策略') : r.name"
            :data-sort-id="r.id"
            class="rule-list-row"
            :class="{ 'aw-sort-placeholder': draggingId === r.id }"
          >
            <td class="aw-mobile-sort">
              <div class="flex flex-col items-center sm:flex-row sm:gap-1.5">
                <span class="text-[var(--text-tertiary)] sm:w-6"
                  >#{{ i + 1 }}</span
                >
                <button
                  v-if="!isAdBlock(r) && !isFinalStrategy(r)"
                  type="button"
                  class="aw-action-button aw-action-neutral !h-7 !w-7 touch-none select-none !px-0 cursor-grab active:cursor-grabbing"
                  :disabled="sorting || saving"
                  :title="translate('上下拖动排序，也可使用方向键')"
                  :aria-label="translate('调整 {0} 的顺序', r.name)"
                  @pointerdown="start($event, r)"
                  @keydown="keydown($event, r)"
                  @dragstart.prevent
                >
                  <GripVertical :size="15" />
                </button>
                <span
                  v-else
                  role="img"
                  class="flex h-7 w-7 shrink-0 items-center justify-center rounded-full border border-[var(--border-light)] text-[var(--text-tertiary)]"
                  :aria-label="
                    isAdBlock(r)
                      ? translate('固定在首位')
                      : translate('固定在末位')
                  "
                  :title="
                    isAdBlock(r)
                      ? translate('固定在首位')
                      : translate('固定在末位')
                  "
                >
                  <LockKeyhole :size="13" aria-hidden="true" />
                </span>
              </div>
            </td>
            <td class="aw-mobile-name">
              <div class="flex min-w-0 flex-wrap items-center gap-1.5">
                <FlagText
                  class="aw-row-title-text min-w-0 font-medium text-[var(--text-primary)]"
                  :text="isFinalStrategy(r) ? translate('最终策略') : r.name"
                /><small
                  v-if="r.is_system"
                  class="inline-flex shrink-0 whitespace-nowrap rounded-full bg-[var(--button-primary-bg)] px-2 py-0.5 text-[10px] text-[var(--button-primary-text)]"
                  >{{ translate("系统默认") }}</small
                >
              </div>
            </td>
            <td :data-label="translate('类型')">
              <span
                class="inline-block max-w-full truncate whitespace-nowrap rounded bg-[var(--button-secondary-bg)] px-2 py-1 text-xs"
                :title="typeLabel(r)"
                >{{ typeLabel(r) }}</span
              >
            </td>
            <td :data-label="translate('匹配')" :title="valueLabel(r)">
              <span class="block truncate">{{ valueLabel(r) }}</span>
            </td>
            <td class="aw-mobile-metric">
              <span>{{ actionLabel(r) }}</span>
            </td>
            <td class="aw-mobile-status">
              <button
                class="aw-action-button"
                :class="
                  r.enabled && !geoState(r)
                    ? 'aw-action-success'
                    : 'aw-action-neutral'
                "
                :disabled="
                  sorting || saving || isAdBlock(r) || isFinalStrategy(r)
                "
                :title="statusToggleTitle(r)"
                @click="$emit('toggle', r)"
              >
                {{
                  geoState(r) ||
                  (r.enabled ? translate("启用") : translate("停用"))
                }}
              </button>
            </td>
            <td class="aw-mobile-actions">
              <div class="flex flex-wrap gap-2 sm:flex-nowrap">
                <button
                  v-if="!r.is_system || isFinalStrategy(r)"
                  class="aw-action-button aw-action-neutral"
                  :disabled="sorting || saving"
                  @click="$emit('edit', r)"
                >
                  <Edit3 :size="13" />{{ translate("编辑") }}
                </button>
                <button
                  v-if="
                    r.outbound === 'proxy' &&
                    !r.is_system &&
                    !isFinalStrategy(r)
                  "
                  class="aw-action-button aw-action-neutral"
                  :disabled="sorting || saving || strategyLoadingId !== null"
                  @click="$emit('editStrategy', r)"
                >
                  <RefreshCw
                    v-if="strategyLoadingId === r.id"
                    :size="13"
                    class="animate-spin"
                  />
                  <Settings2 v-else :size="13" />{{ translate("编辑策略") }}
                </button>
                <button
                  v-if="!r.is_system"
                  class="aw-action-button aw-action-danger"
                  :disabled="sorting || saving"
                  @click="$emit('remove', r)"
                >
                  <Trash2 :size="13" />{{ translate("删除") }}
                </button>
                <button
                  class="aw-action-button aw-action-neutral"
                  @click="$emit('detail', r)"
                >
                  <Eye :size="13" />{{ translate("查看") }}
                </button>
              </div>
            </td>
          </CompactRow>
        </tbody>
      </table>
    </div>
  </section>
</template>
