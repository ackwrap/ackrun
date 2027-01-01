<script setup lang="ts">
import { displayLocale, translate } from "@/services/i18n";
import { computed, ref, watch } from "vue";
import {
  ChevronDown,
  Clock3,
  Database,
  RefreshCw,
  Search,
} from "lucide-vue-next";
import GeoSetList from "./GeoSetList.vue";
import { geoSummary, failedSet, pendingSet } from "./geoRuleSets";
import Modal from "@/components/ui/Modal.vue";
import AdaptiveActionBar from "@/components/ui/AdaptiveActionBar.vue";
import { api } from "@/services/api";
import type {
  GeoAsset,
  GeoAssetRequest,
  GeoRuleSet,
  GeoLookupResponse,
  GeoDomainsResponse,
} from "@/services/types";
const p = defineProps<{ geoAssets: GeoAsset[]; syncing: boolean }>(),
  emit = defineEmits<{
    syncAll: [];
    syncOne: [GeoAsset];
    refreshSet: [GeoRuleSet];
    update: [GeoAsset, GeoAssetRequest];
  }>(),
  target = ref(""),
  dns = ref("aliyun-doh"),
  result = ref<GeoLookupResponse | null>(null),
  error = ref(""),
  lookingUp = ref(false),
  tag = ref(""),
  tags = ref<GeoDomainsResponse | null>(null),
  tagError = ref(""),
  lookingUpTag = ref(false),
  drafts = ref<Record<number, GeoAssetRequest>>({}),
  editing = ref<number | null>(null);
const both = ref(false);
const queries = ref<Record<number, boolean>>({});
const sets = computed(() => p.geoAssets.flatMap((a) => a.rule_sets ?? []));
const needsAttention = computed(() =>
  sets.value.some((r) => pendingSet(r) || failedSet(r)),
);
function shortTime(ms: number) {
  return new Date(ms).toLocaleString(displayLocale.value, {
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  });
}
function edit(x: GeoAsset, all = false) {
  both.value = all;
  editing.value = x.id;
}
const activeSyncProgress = computed(() =>
  Math.round(
    p.geoAssets.find((item) => item.sync_status === "syncing")?.sync_progress ||
      0,
  ),
);
const failedAssetCount = computed(
  () => p.geoAssets.filter((item) => item.sync_status === "failed").length,
);
watch(
  [() => p.geoAssets, editing],
  ([a]) =>
    a.forEach((x) => {
      if (editing.value !== x.id || !drafts.value[x.id]) {
        drafts.value[x.id] = {
          use_proxy: x.use_proxy,
          catch_up: x.catch_up,
          sync_rules: x.sync_rules,
          sync_mode: x.sync_mode || "off",
          sync_time: x.sync_time || "03:30:00",
          sync_weekday: x.sync_weekday || 0,
        };
      }
    }),
  { immediate: true },
);
const asset = computed(() => p.geoAssets.find((x) => x.id === editing.value));
const tagResultTitle = computed(() =>
  tags.value
    ? translate("{0} · 共 {1} 条", tags.value.tag, tags.value.total)
    : translate("GeoSite 反查结果"),
);
const geoLookupResultTitle = computed(() =>
  result.value?.target
    ? translate("Geo 查询结果 · {0}", result.value.target)
    : translate("GeoIP 查询结果"),
);
function formatUpdatedAt(value: number) {
  if (!value) return translate("尚未更新");
  const timestamp = value < 1_000_000_000_000 ? value * 1000 : value;
  return new Date(timestamp).toLocaleString(displayLocale.value, {
    hourCycle: "h23",
  });
}
async function lookup() {
  if (lookingUp.value) return;
  lookingUp.value = true;
  result.value = null;
  try {
    error.value = "";
    if (!p.geoAssets.some((x) => x.type === "geoip" && x.available)) {
      error.value = translate("GeoIP 数据库文件不存在，请先更新 GeoIP 数据库");
      return;
    }
    result.value = await api.lookupGeo(target.value.trim(), dns.value);
  } catch (e: any) {
    error.value = e.message;
  } finally {
    lookingUp.value = false;
  }
}
async function lookupTag(offset = 0) {
  if (lookingUpTag.value) return;
  lookingUpTag.value = true;
  try {
    tagError.value = "";
    if (!p.geoAssets.some((x) => x.type === "geosite" && x.available)) {
      tagError.value = translate(
        "GeoSite 数据库文件不存在，请先更新 GeoSite 数据库",
      );
      return;
    }
    tags.value = await api.lookupGeositeDomains(tag.value.trim(), 100, offset);
  } catch (e: any) {
    tagError.value = e.message;
  } finally {
    if (tagError.value) tags.value = null;
    lookingUpTag.value = false;
  }
}
function saveAssetSchedule() {
  const current = asset.value;
  if (!current) return;
  const draft = drafts.value[current.id];
  if (!draft) return;
  emit("update", current, {
    ...draft,
    apply_to_all: both.value,
    sync_time:
      draft.sync_mode !== "off"
        ? draft.sync_time || "03:30:00"
        : draft.sync_time,
  });
  editing.value = null;
}
</script>
<template>
  <section
    class="rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5"
  >
    <details class="geo-disclosure">
      <summary
        class="flex cursor-pointer list-none items-center justify-between gap-3 [&::-webkit-details-marker]:hidden"
      >
        <h3 class="flex items-center gap-2 font-semibold">
          <Database :size="17" />{{ translate("Geo 数据库") }}
        </h3>
        <span
          class="flex items-center gap-2 text-xs"
          :class="
            (failedAssetCount || sets.some(failedSet)) && !syncing
              ? 'text-[var(--color-error)]'
              : 'text-[var(--text-secondary)]'
          "
        >
          {{
            syncing
              ? translate("更新中 {0}%", activeSyncProgress)
              : failedAssetCount
                ? translate("{0} 项更新失败", failedAssetCount)
                : needsAttention
                  ? geoSummary(sets)
                  : translate(
                      "{0} / {1} 可用",
                      geoAssets.filter((x) => x.available).length,
                      geoAssets.length,
                    ) + (sets.length ? " · " + geoSummary(sets) : "")
          }}
          <ChevronDown :size="16" class="disclosure-arrow shrink-0" />
        </span>
      </summary>
      <AdaptiveActionBar
        id="geo-database-actions"
        :label="translate('数据库操作')"
        class="mb-4 mt-4"
      >
        <template #title>
          <button
            v-if="
              geoAssets.length > 1 &&
              geoAssets.every((a) => a.catch_up !== undefined)
            "
            class="aw-action-button aw-action-neutral"
            @click="edit(geoAssets[0], true)"
          >
            <Clock3 :size="13" />{{ translate("统一更新计划") }}
          </button>
          <h4 v-else class="text-sm text-[var(--text-secondary)]">
            {{ translate("更新与查询") }}
          </h4>
        </template>
        <button
          class="aw-action-button aw-action-neutral"
          :disabled="syncing"
          @click="$emit('syncAll')"
        >
          <RefreshCw :size="13" :class="syncing ? 'animate-spin' : ''" />{{
            syncing
              ? translate("更新中 {0}%", activeSyncProgress)
              : translate("更新全部")
          }}
        </button>
      </AdaptiveActionBar>
      <div class="grid gap-3 lg:grid-cols-2">
        <article
          v-for="x in geoAssets"
          :key="x.id"
          class="relative min-w-0 self-start rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-base)] p-3"
        >
          <AdaptiveActionBar
            :id="`geo-asset-actions-${x.id}`"
            :label="translate('{0}操作', x.name)"
          >
            <template #title>
              <div class="min-w-0">
                <div class="flex flex-wrap items-center gap-2">
                  <b>{{ x.name }}</b>
                  <span class="text-[11px] text-[var(--text-secondary)]">
                    {{
                      x.source === "loyalsoldier" ? "Loyalsoldier" : "SagerNet"
                    }}
                  </span>
                  <span
                    class="text-[11px]"
                    :class="
                      x.sync_status === 'failed'
                        ? 'text-[var(--color-error)]'
                        : x.sync_status === 'syncing'
                          ? 'text-[var(--color-primary)]'
                          : 'text-[var(--text-tertiary)]'
                    "
                  >
                    {{
                      x.sync_status === "syncing"
                        ? translate(
                            "更新中 {0}%",
                            Math.round(x.sync_progress || 0),
                          )
                        : x.sync_status
                    }}
                  </span>
                </div>
              </div>
            </template>
            <button
              class="aw-action-button aw-action-neutral"
              :disabled="syncing"
              @click="$emit('syncOne', x)"
            >
              <RefreshCw
                :size="13"
                :class="x.sync_status === 'syncing' ? 'animate-spin' : ''"
              />
              {{
                x.sync_status === "syncing"
                  ? `${Math.round(x.sync_progress || 0)}%`
                  : translate("更新")
              }}
            </button>
            <button class="aw-action-button aw-action-neutral" @click="edit(x)">
              <Clock3 :size="13" />{{ translate("自动更新") }}
            </button>
          </AdaptiveActionBar>
          <div
            class="mt-2 flex flex-wrap gap-x-3 gap-y-1 text-xs text-[var(--text-secondary)]"
          >
            <span v-if="x.cached_updated_at"
              >{{ translate("上次") }}
              {{ shortTime(x.cached_updated_at) }}</span
            >
            <span v-if="x.next_sync_at"
              >{{ translate("下次") }} {{ shortTime(x.next_sync_at) }}</span
            >
            <span v-else-if="x.sync_mode === 'off'">{{
              translate("未启用自动更新")
            }}</span>
            <span v-if="x.sync_rules === false && x.sync_mode !== 'off'">{{
              translate("仅新分类")
            }}</span>
          </div>
          <p
            v-if="x.sync_status === 'failed'"
            class="mt-2 text-xs text-[var(--color-error)]"
          >
            {{
              x.available
                ? translate("更新失败，沿用旧版")
                : translate("下载失败")
            }}
          </p>
          <div
            v-if="x.sync_status === 'syncing'"
            class="absolute inset-x-0 bottom-0 h-1 overflow-hidden rounded-full bg-[var(--button-secondary-bg)]"
          >
            <div
              class="h-full rounded-full bg-[var(--color-info)] transition-[width] duration-200"
              :style="{ width: `${Math.max(2, x.sync_progress || 0)}%` }"
            />
          </div>
          <div
            class="relative mt-3 min-h-11 border-t border-[var(--border-light)] pt-2"
          >
            <button
              type="button"
              class="aw-action-button aw-action-neutral absolute right-0 top-2"
              :aria-expanded="!!queries[x.id]"
              @click="queries[x.id] = !queries[x.id]"
            >
              {{ translate("查询")
              }}<ChevronDown
                :size="14"
                :class="{ 'rotate-180': queries[x.id] }"
              />
            </button>
            <details v-if="x.rule_sets?.length">
              <summary
                class="mr-24 flex min-h-8 cursor-pointer list-none items-center gap-2 text-xs text-[var(--text-secondary)]"
              >
                {{ geoSummary(x.rule_sets) }} <ChevronDown :size="14" />
              </summary>
              <GeoSetList
                :sets="x.rule_sets"
                @refresh="$emit('refreshSet', $event)"
              />
            </details>
          </div>
          <div v-show="queries[x.id]">
            <section
              v-if="x.type === 'geoip'"
              class="mt-4 border-t border-[var(--border-light)] pt-4"
            >
              <h4 class="text-sm font-medium">{{ translate("GeoIP 查询") }}</h4>
              <div
                class="mt-3 grid gap-2 sm:grid-cols-[minmax(0,1fr)_160px_auto]"
              >
                <input
                  v-model="target"
                  :placeholder="translate('域名或 IP')"
                  @keydown.enter="lookup"
                />
                <select v-model="dns" :aria-label="translate('DNS 解析')">
                  <option
                    v-for="server in [
                      'cloudflare-doh',
                      'google-doh',
                      'aliyun-doh',
                      'tencent-doh',
                      'system',
                    ]"
                    :key="server"
                  >
                    {{ server }}
                  </option>
                </select>
                <button
                  class="aw-action-button aw-action-neutral"
                  :disabled="!x.available || lookingUp"
                  :title="
                    x.available
                      ? translate('查询 GeoIP')
                      : translate('数据库文件不存在，请先更新')
                  "
                  @click="lookup"
                >
                  <Search :size="13" />{{
                    lookingUp ? translate("查询中…") : translate("查询")
                  }}
                </button>
              </div>
              <p
                v-if="!x.available"
                class="mt-2 text-xs text-[var(--text-tertiary)]"
              >
                {{ translate("数据库文件不存在，请先点击“更新”后查询。") }}
              </p>
              <p
                v-if="error"
                role="alert"
                class="mt-2 text-xs text-[var(--color-error)]"
              >
                {{ error }}
              </p>
            </section>
            <section
              v-else-if="x.type === 'geosite'"
              class="mt-4 border-t border-[var(--border-light)] pt-4"
            >
              <h4 class="text-sm font-medium">
                {{ translate("GeoSite 查询") }}
              </h4>
              <div class="mt-3 grid gap-2 sm:grid-cols-[minmax(0,1fr)_auto]">
                <input
                  v-model="tag"
                  :placeholder="translate('输入 GeoSite tag')"
                  @keydown.enter="lookupTag()"
                />
                <button
                  class="aw-action-button aw-action-neutral"
                  :disabled="!x.available || lookingUpTag"
                  :title="
                    x.available
                      ? translate('反查 GeoSite 条目')
                      : translate('数据库文件不存在，请先更新')
                  "
                  @click="lookupTag()"
                >
                  <Search :size="13" />{{
                    lookingUpTag ? translate("查询中…") : translate("查询")
                  }}
                </button>
              </div>
              <p
                v-if="!x.available"
                class="mt-2 text-xs text-[var(--text-tertiary)]"
              >
                {{ translate("数据库文件不存在，请先点击“更新”后反查。") }}
              </p>
              <p
                v-if="tagError"
                role="alert"
                class="mt-2 text-xs text-[var(--color-error)]"
              >
                {{ tagError }}
              </p>
            </section>
          </div>
        </article>
      </div>
    </details>
    <Modal
      :open="!!result"
      :title="geoLookupResultTitle"
      size="lg"
      @close="result = null"
    >
      <div v-if="result" class="space-y-4">
        <div class="grid gap-3 sm:grid-cols-3">
          <div
            class="rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-base)] p-3"
          >
            <small class="text-[var(--text-tertiary)]">{{
              translate("查询目标")
            }}</small>
            <strong class="mt-1 block break-all text-sm">{{
              result.target
            }}</strong>
          </div>
          <div
            class="rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-base)] p-3"
          >
            <small class="text-[var(--text-tertiary)]">{{
              translate("目标类型")
            }}</small>
            <strong class="mt-1 block text-sm">
              {{
                result.target_type === "ip"
                  ? translate("IP 地址")
                  : translate("域名")
              }}
            </strong>
          </div>
          <div
            class="rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-base)] p-3"
          >
            <small class="text-[var(--text-tertiary)]">{{
              translate("DNS 解析")
            }}</small>
            <strong class="mt-1 block truncate text-sm">
              {{
                result.target_type === "domain"
                  ? result.dns_server
                  : translate("无需解析")
              }}
            </strong>
          </div>
        </div>

        <section v-if="result.target_type === 'domain'">
          <h4 class="mb-2 font-medium">{{ translate("解析地址") }}</h4>
          <div v-if="result.resolved_ips.length" class="flex flex-wrap gap-2">
            <span
              v-for="ip in result.resolved_ips"
              :key="ip"
              class="rounded-full border border-[var(--border-default)] bg-[var(--bg-base)] px-2.5 py-1 font-mono text-xs"
            >
              {{ ip }}
            </span>
          </div>
          <p v-else class="text-xs text-[var(--text-tertiary)]">
            {{ translate("未解析到 IP 地址") }}
          </p>
        </section>

        <div
          class="grid gap-3"
          :class="result.target_type === 'domain' ? 'sm:grid-cols-2' : ''"
        >
          <section
            class="rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-base)] p-4"
          >
            <div class="mb-3 flex items-center justify-between gap-3">
              <h4 class="font-medium">{{ translate("GeoIP 命中") }}</h4>
              <span class="text-xs text-[var(--text-tertiary)]">
                {{ result.geoip_matches.length }} {{ translate("条") }}
              </span>
            </div>
            <div v-if="result.geoip_matches.length" class="space-y-2">
              <div
                v-for="match in result.geoip_matches"
                :key="match"
                class="break-all rounded-[var(--radius-md)] bg-[var(--bg-surface)] px-3 py-2 font-mono text-xs"
              >
                {{ match }}
              </div>
            </div>
            <p v-else class="text-xs text-[var(--text-tertiary)]">
              {{ translate("暂无匹配结果") }}
            </p>
          </section>

          <section
            v-if="result.target_type === 'domain'"
            class="rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-base)] p-4"
          >
            <div class="mb-3 flex items-center justify-between gap-3">
              <h4 class="font-medium">{{ translate("GeoSite 命中") }}</h4>
              <span class="text-xs text-[var(--text-tertiary)]">
                {{ result.geosite_matches.length }} {{ translate("条") }}
              </span>
            </div>
            <div
              v-if="result.geosite_matches.length"
              class="flex flex-wrap gap-2"
            >
              <span
                v-for="match in result.geosite_matches"
                :key="match"
                class="rounded-full border border-[var(--border-default)] bg-[var(--bg-surface)] px-2.5 py-1 text-xs"
              >
                {{ match }}
              </span>
            </div>
            <p v-else class="text-xs text-[var(--text-tertiary)]">
              {{ translate("暂无匹配结果") }}
            </p>
          </section>
        </div>

        <section>
          <h4 class="mb-2 font-medium">{{ translate("数据库状态") }}</h4>
          <div class="grid gap-2 sm:grid-cols-2">
            <div
              v-for="item in result.geo_assets"
              :key="item.type"
              class="flex items-start justify-between gap-3 rounded-[var(--radius-lg)] border border-[var(--border-default)] px-3 py-2.5"
            >
              <div class="min-w-0">
                <b>{{ item.name }}</b>
                <small class="mt-0.5 block text-[var(--text-tertiary)]">
                  {{ formatUpdatedAt(item.updated_at) }}
                </small>
                <small
                  v-if="item.error"
                  class="mt-1 block text-[var(--color-error)]"
                >
                  {{ item.error }}
                </small>
              </div>
              <span
                class="shrink-0 rounded-full px-2 py-0.5 text-[11px]"
                :class="
                  item.ready
                    ? 'bg-[var(--color-success-bg)] text-[var(--color-success)]'
                    : 'bg-[var(--color-error-bg)] text-[var(--color-error)]'
                "
              >
                {{ item.ready ? translate("可用") : translate("未就绪") }}
              </span>
            </div>
          </div>
        </section>

        <p
          v-if="
            result.message &&
            !['查询完成', 'Query complete'].includes(result.message)
          "
          class="rounded-[var(--radius-lg)] border border-[var(--color-warning)] bg-[var(--color-warning-bg)] px-3 py-2 text-xs text-[var(--color-warning)]"
        >
          {{ result.message }}
        </p>
      </div>
    </Modal>
    <Modal
      :open="!!tags"
      :title="tagResultTitle"
      size="lg"
      @close="tags = null"
    >
      <template v-if="tags">
        <p
          v-if="
            tags.message &&
            !['查询完成', 'Query complete'].includes(tags.message)
          "
          role="status"
          class="mb-3 rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-base)] px-3 py-2 text-xs text-[var(--text-secondary)]"
        >
          {{ tags.message }}
        </p>
        <div v-if="tags.suggestions.length" class="mb-3 flex flex-wrap gap-2">
          <button
            v-for="s in tags.suggestions"
            :key="s"
            class="aw-filter-chip"
            :disabled="lookingUpTag"
            @click="
              tag = s;
              lookupTag();
            "
          >
            {{ s }}
          </button>
        </div>
        <div
          class="max-h-[55vh] overflow-auto rounded-[var(--radius-lg)] border border-[var(--border-default)]"
        >
          <div
            v-for="x in tags.items"
            :key="`${x.type}:${x.value}`"
            class="border-b border-[var(--border-light)] px-3 py-2 last:border-b-0"
          >
            <span class="mr-2 text-[var(--text-tertiary)]">{{ x.type }}</span
            >{{ x.value }}
          </div>
        </div>
      </template>
      <template #footer>
        <button
          class="aw-action-button aw-action-neutral"
          :disabled="lookingUpTag || !tags?.offset"
          @click="lookupTag(Math.max(0, tags!.offset - tags!.limit))"
        >
          {{ translate("上一页") }}
        </button>
        <button
          class="aw-action-button aw-action-neutral"
          :disabled="
            lookingUpTag || !tags || tags.offset + tags.limit >= tags.total
          "
          @click="lookupTag(tags!.offset + tags!.limit)"
        >
          {{ translate("下一页") }}
        </button>
      </template>
    </Modal>
    <Modal
      :open="!!asset"
      :title="
        both
          ? translate('统一更新计划')
          : asset
            ? `${asset.name} ${translate('自动更新')}`
            : translate('自动更新')
      "
      size="md"
      @close="editing = null"
    >
      <template v-if="asset && drafts[asset.id]">
        <div class="grid gap-3 sm:grid-cols-3">
          <label class="text-xs"
            >{{ translate("周期") }}
            <select
              v-model="drafts[asset.id].sync_mode"
              @change="
                drafts[asset.id].sync_mode !== 'off' &&
                !drafts[asset.id].sync_time &&
                (drafts[asset.id].sync_time = '03:30:00')
              "
            >
              <option
                v-for="x in ['off', 'daily', 'weekly', 'monthly']"
                :key="x"
              >
                {{ x }}
              </option>
            </select>
          </label>
          <label class="text-xs"
            >{{ translate("时间") }}
            <input
              v-model="drafts[asset.id].sync_time"
              type="time"
              step="1"
              :disabled="drafts[asset.id].sync_mode === 'off'"
            />
          </label>
          <label class="text-xs"
            >{{ translate("星期/日期") }}
            <input
              v-model.number="drafts[asset.id].sync_weekday"
              type="number"
            />
          </label>
        </div>
        <p v-if="both" class="mt-3 text-sm">
          {{ translate("同时应用到 GeoIP 和 GeoSite") }}
        </p>
        <label
          v-if="asset.sync_rules !== undefined"
          class="mt-4 flex items-center gap-2 text-xs"
          ><input v-model="drafts[asset.id].sync_rules" type="checkbox" />{{
            translate("自动更新已引用的分类")
          }}</label
        >
        <label
          v-if="asset.catch_up !== undefined"
          class="mt-4 flex items-center gap-2 text-xs"
          ><input v-model="drafts[asset.id].catch_up" type="checkbox" />{{
            translate("启动时补一次错过的更新")
          }}</label
        >
        <template v-if="!both">
          <label class="mt-4 flex items-center gap-2 text-xs">
            <input v-model="drafts[asset.id].use_proxy" type="checkbox" />{{
              translate("下载走代理")
            }}
          </label>
        </template>
      </template>
      <template #footer>
        <button
          class="aw-action-button aw-action-neutral"
          @click="editing = null"
        >
          {{ translate("取消") }}
        </button>
        <button
          class="aw-action-button aw-action-success"
          @click="saveAssetSchedule"
        >
          {{ translate("保存") }}
        </button>
      </template>
    </Modal>
  </section>
</template>

<style scoped>
.disclosure-arrow {
  transition: transform 0.15s;
}
.geo-disclosure[open] > summary .disclosure-arrow {
  transform: rotate(180deg);
}
</style>
